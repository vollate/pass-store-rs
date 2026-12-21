use base64::engine::general_purpose::STANDARD;
use base64::Engine;
use hmac::{Hmac, Mac};
use sha1::Sha1;
use sha2::{Digest, Sha256};

use crate::api::SshHostKeyDetails;

type HmacSha1 = Hmac<Sha1>;

/// Returns the SSH host and port for an SSH URL. Other URLs return `None`.
pub fn ssh_remote_endpoint(url: &str) -> Option<(String, u16)> {
    let value = url.trim();
    let (prefix, rest) = value.split_once(':')?;
    let authority = if let Some(rest) = rest.strip_prefix("//") {
        if !prefix.eq_ignore_ascii_case("ssh") {
            return None;
        }
        rest.split(['/', '?', '#']).next()?
    } else if prefix.rsplit('@').next()?.starts_with('[') {
        // Bracketed IPv6 in SCP syntax: the first colon is inside the host.
        &value[..=value.find("]:")?]
    } else {
        // SCP syntax has no port; an @ in the path is not userinfo.
        if prefix.contains('/') {
            return None;
        }
        prefix
    };
    let host_port = authority.rsplit('@').next()?;
    let (host, port) = split_host_port(host_port)?;
    Some((canonical_host(&host)?, port))
}

fn canonical_host(host: &str) -> Option<String> {
    if let Ok(ip) = host.parse::<std::net::Ipv6Addr>() {
        return Some(ip.to_string());
    }
    let host = host.strip_suffix('.').unwrap_or(host);
    if host.split('.').any(|label| {
        label.is_empty()
            || !label.bytes().all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_'))
    }) {
        return None;
    }
    Some(host.to_ascii_lowercase())
}

// https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/githubs-ssh-key-fingerprints
// OpenSSH hashes the entire wire blob. RSA SHA-2 signatures still use an ssh-rsa key.
const GITHUB_PINS: &[(&str, &str)] = &[
    ("ssh-ed25519", "SHA256:+DiY3wvvV6TuJJhbpZisF/zLDA0zPMSvHdkr4UvCOqU"),
    ("ecdsa-sha2-nistp256", "SHA256:p2QAMXNIC1TJYWeIOttrVc98/R1BUFWu3/LiyKgUfQM"),
    ("ssh-rsa", "SHA256:uNiVztksCsDhcc0u9e8BujQXVUpKZIDTMczCvj3tD2s"),
];

pub(crate) fn presented_key(
    host: &str,
    port: u16,
    algorithm: &str,
    raw: &[u8],
) -> SshHostKeyDetails {
    let fingerprint = if raw.is_empty() {
        String::new()
    } else {
        let digest = base64::engine::general_purpose::STANDARD_NO_PAD.encode(Sha256::digest(raw));
        format!("SHA256:{digest}")
    };
    SshHostKeyDetails {
        host: host.to_owned(),
        port,
        algorithm: algorithm.to_owned(),
        fingerprint,
        is_github: matches!((host, port), ("github.com", 22) | ("ssh.github.com", 443)),
    }
}

/// Only the URL selects a service. A callback for a different host must never
/// redirect a pinned connection into first-use enrollment (or vice versa).
pub(crate) fn verify_host_key(
    stored: &str,
    connected_host: &str,
    details: &SshHostKeyDetails,
    raw: &[u8],
) -> RemoteHostKeyTrust {
    let host = details.host.as_str();
    if canonical_host(connected_host).as_deref() != Some(host)
        || raw.is_empty()
        || details.algorithm == "unknown"
        || (!details.is_github && matches!(host, "github.com" | "ssh.github.com"))
    {
        return RemoteHostKeyTrust::Changed;
    }
    let local =
        remote_host_key_trust(stored, connected_host, details.port, &details.algorithm, raw);
    if !details.is_github || local == RemoteHostKeyTrust::Rejected {
        return local;
    }
    if GITHUB_PINS.contains(&(details.algorithm.as_str(), details.fingerprint.as_str())) {
        RemoteHostKeyTrust::Trusted
    } else {
        RemoteHostKeyTrust::Rejected
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RemoteHostKeyTrust {
    Trusted,
    Unknown,
    Changed,
    // Explicit revocation or invalid trust data cannot be overridden by a pin.
    Rejected,
}

/// True when [key] for [hostname]:[port] is listed in OpenSSH `known_hosts` text
/// and is not revoked.
#[cfg(test)]
pub fn remote_host_key_is_trusted(
    known_hosts: &str,
    hostname: &str,
    port: u16,
    key_type: &str,
    key: &[u8],
) -> bool {
    remote_host_key_trust(known_hosts, hostname, port, key_type, key) == RemoteHostKeyTrust::Trusted
}

/// Whether the presented host key matches stored lines for that host.
///
/// `Unknown` means this host has no stored key yet. `Changed` means a stored
/// line for the host does not match. Revocation and invalid data fail closed.
pub fn remote_host_key_trust(
    known_hosts: &str,
    hostname: &str,
    port: u16,
    key_type: &str,
    key: &[u8],
) -> RemoteHostKeyTrust {
    let candidates = host_candidates(hostname, port);
    let mut saw_host = false;
    let mut trusted = false;
    for line in known_hosts.lines() {
        if line.trim().is_empty() || line.trim_start().starts_with('#') {
            continue;
        }
        let Some(entry) = parse_known_host_line(line) else {
            return RemoteHostKeyTrust::Rejected;
        };
        if !host_list_matches(entry.hosts, &candidates) {
            continue;
        }
        // A corrupt key for another host must not block this connection.
        let Some(stored_key) = entry.encoded_key.and_then(decode_known_host_key) else {
            return RemoteHostKeyTrust::Rejected;
        };
        saw_host = true;
        if entry.revoked && entry.key_type == key_type && stored_key == key {
            return RemoteHostKeyTrust::Rejected;
        }
        if entry.cert_authority {
            continue;
        }
        if entry.key_type == key_type && stored_key == key {
            trusted = true;
        }
    }
    if trusted {
        RemoteHostKeyTrust::Trusted
    } else if saw_host {
        RemoteHostKeyTrust::Changed
    } else {
        RemoteHostKeyTrust::Unknown
    }
}

pub fn format_known_host_line(hostname: &str, port: u16, key_type: &str, key: &[u8]) -> String {
    let host = hostname.trim().trim_matches(|c| c == '[' || c == ']');
    let name = if port == 22 { host.to_string() } else { format!("[{host}]:{port}") };
    format!("{name} {key_type} {}\n", STANDARD.encode(key))
}

struct KnownHostEntry<'a> {
    hosts: &'a str,
    key_type: &'a str,
    encoded_key: Option<&'a str>,
    revoked: bool,
    cert_authority: bool,
}

fn parse_known_host_line(line: &str) -> Option<KnownHostEntry<'_>> {
    let mut parts = line.split_whitespace();
    let first = parts.next()?;
    let (marker, hosts) = if let Some(marker) = first.strip_prefix('@') {
        (Some(marker), parts.next()?)
    } else {
        (None, first)
    };
    if !matches!(marker, None | Some("revoked" | "cert-authority")) {
        return None;
    }
    if hosts.starts_with('|') {
        let (salt, hash) = hosts.strip_prefix("|1|")?.split_once('|')?;
        if decode_known_host_key(salt)?.is_empty() || decode_known_host_key(hash)?.len() != 20 {
            return None;
        }
    }
    let key_type = parts.next()?;
    let encoded_key = parts.next();
    // A fragment without even a recognizable key type has ambiguous scope.
    if encoded_key.is_none() && !key_type.contains('-') {
        return None;
    }
    Some(KnownHostEntry {
        hosts,
        key_type,
        encoded_key,
        revoked: marker == Some("revoked"),
        cert_authority: marker == Some("cert-authority"),
    })
}

fn decode_known_host_key(token: &str) -> Option<Vec<u8>> {
    STANDARD
        .decode(token)
        .ok()
        .or_else(|| base64::engine::general_purpose::STANDARD_NO_PAD.decode(token).ok())
}

fn host_candidates(hostname: &str, port: u16) -> Vec<String> {
    // Include the spelling seen by older clients for hashed entries, alongside
    // the normalized name and its fully-qualified (trailing dot) spelling.
    let mut names = vec![hostname.to_string()];
    if let Some(host) = canonical_host(hostname) {
        if !host.contains(':') {
            names.push(format!("{host}."));
        }
        names.push(host);
    }
    names.sort();
    names.dedup();
    let mut candidates = Vec::new();
    for name in names {
        candidates.push(format!("[{name}]:{port}"));
        if port == 22 {
            candidates.push(name);
        }
    }
    candidates
}

fn host_list_matches(list: &str, candidates: &[String]) -> bool {
    let mut matched = false;
    for pattern in list.split(',') {
        let pattern = pattern.trim();
        if pattern.is_empty() {
            continue;
        }
        let (negated, pattern) = match pattern.strip_prefix('!') {
            Some(rest) => (true, rest),
            None => (false, pattern),
        };
        let hit = candidates.iter().any(|candidate| host_pattern_matches(pattern, candidate));
        if hit && negated {
            return false;
        }
        if hit {
            matched = true;
        }
    }
    matched
}

fn host_pattern_matches(pattern: &str, candidate: &str) -> bool {
    if let Some(rest) = pattern.strip_prefix("|1|") {
        return hashed_host_matches(rest, candidate);
    }
    glob_match(pattern.to_ascii_lowercase().as_bytes(), candidate.as_bytes())
}

fn hashed_host_matches(salt_and_hash: &str, candidate: &str) -> bool {
    let Some((salt_b64, hash_b64)) = salt_and_hash.split_once('|') else {
        return false;
    };
    let Some(salt) = decode_known_host_key(salt_b64) else {
        return false;
    };
    let Some(expected) = decode_known_host_key(hash_b64) else {
        return false;
    };
    hmac_sha1(&salt, candidate.as_bytes()).as_deref() == Some(expected.as_slice())
}

fn hmac_sha1(key: &[u8], data: &[u8]) -> Option<Vec<u8>> {
    let mut mac = HmacSha1::new_from_slice(key).ok()?;
    mac.update(data);
    Some(mac.finalize().into_bytes().to_vec())
}

fn glob_match(pattern: &[u8], text: &[u8]) -> bool {
    let mut pattern_index = 0;
    let mut text_index = 0;
    let mut star_pattern = None;
    let mut star_text = 0;
    while text_index < text.len() {
        if pattern_index < pattern.len()
            && (pattern[pattern_index] == b'?' || pattern[pattern_index] == text[text_index])
        {
            pattern_index += 1;
            text_index += 1;
        } else if pattern_index < pattern.len() && pattern[pattern_index] == b'*' {
            star_pattern = Some(pattern_index);
            star_text = text_index;
            pattern_index += 1;
        } else if let Some(star) = star_pattern {
            pattern_index = star + 1;
            star_text += 1;
            text_index = star_text;
        } else {
            return false;
        }
    }
    while pattern_index < pattern.len() && pattern[pattern_index] == b'*' {
        pattern_index += 1;
    }
    pattern_index == pattern.len()
}

fn split_host_port(host_port: &str) -> Option<(String, u16)> {
    let (host, suffix) = if let Some(rest) = host_port.strip_prefix('[') {
        let (host, after) = rest.split_once(']')?;
        host.parse::<std::net::Ipv6Addr>().ok()?;
        (host, after)
    } else {
        host_port.split_at(host_port.find(':').unwrap_or(host_port.len()))
    };
    let port = if suffix.is_empty() {
        22
    } else {
        let digits = suffix.strip_prefix(':')?;
        if !digits.bytes().all(|b| b.is_ascii_digit()) {
            return None;
        }
        digits.parse::<u16>().ok().filter(|&port| port != 0)?
    };
    Some((host.to_owned(), port))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn hmac_sha1_matches_rfc_2202_case_2() {
        let digest = hmac_sha1(b"Jefe", b"what do ya want for nothing?").expect("hmac");
        assert_eq!(hex_encode(&digest), "effcdf6ae5eb2fa2d27416d5f184df9c259a7c79");
    }

    #[test]
    fn plain_known_host_accepts_only_the_listed_key() {
        let known_hosts = "github.com ssh-ed25519 AAA=\n# comment\n";
        let key = STANDARD.decode("AAA=").unwrap();
        assert!(remote_host_key_is_trusted(known_hosts, "github.com", 22, "ssh-ed25519", &key));
        assert!(!remote_host_key_is_trusted(known_hosts, "gitlab.com", 22, "ssh-ed25519", &key));
        assert!(!remote_host_key_is_trusted(known_hosts, "github.com", 2222, "ssh-ed25519", &key));
    }

    #[test]
    fn bracketed_port_and_revocation_are_honored() {
        let key = STANDARD.decode("AAA=").unwrap();
        let known_hosts = "[git.example.com]:2222 ssh-ed25519 AAA=\n\
            @revoked github.com ssh-ed25519 AAA=\n\
            github.com ssh-ed25519 AAA=\n";
        assert!(remote_host_key_is_trusted(
            known_hosts,
            "git.example.com",
            2222,
            "ssh-ed25519",
            &key
        ));
        assert!(!remote_host_key_is_trusted(known_hosts, "github.com", 22, "ssh-ed25519", &key));
    }

    #[test]
    fn hashed_known_host_matches_the_hashed_name() {
        let salt = b"salt-for-known-host";
        let digest = hmac_sha1(salt, b"github.com").unwrap();
        let known_hosts =
            format!("|1|{}|{} ssh-ed25519 AAA=\n", STANDARD.encode(salt), STANDARD.encode(digest));
        let key = STANDARD.decode("AAA=").unwrap();
        assert!(remote_host_key_is_trusted(&known_hosts, "github.com", 22, "ssh-ed25519", &key));
        assert!(!remote_host_key_is_trusted(&known_hosts, "gitlab.com", 22, "ssh-ed25519", &key));
    }

    #[test]
    fn corrupt_keys_only_block_matching_hosts() {
        let stored = "@revoked *.example.org ssh-rsa %%%\nother.test ssh-ed25519\n";
        let check = |host| remote_host_key_trust(stored, host, 22, "ssh-rsa", b"key");
        assert_eq!(check("github.com"), RemoteHostKeyTrust::Unknown);
        assert_eq!(check("git.example.org"), RemoteHostKeyTrust::Rejected);
        assert_eq!(check("other.test"), RemoteHostKeyTrust::Rejected);
    }

    #[test]
    fn unknown_host_is_distinct_from_a_changed_key() {
        let known_hosts = "github.com ssh-ed25519 AAAA\n";
        let key = STANDARD.decode("AAAA").unwrap();
        let other = STANDARD.decode("AAA=").unwrap();
        assert_eq!(
            remote_host_key_trust(known_hosts, "gitlab.com", 22, "ssh-ed25519", &key),
            RemoteHostKeyTrust::Unknown
        );
        assert_eq!(
            remote_host_key_trust(known_hosts, "github.com", 22, "ssh-ed25519", &other),
            RemoteHostKeyTrust::Changed
        );
    }

    #[test]
    fn ssh_urls_keep_host_and_port() {
        assert_eq!(
            ssh_remote_endpoint("git@github.com:org/repo.git"),
            Some(("github.com".to_string(), 22))
        );
        assert_eq!(
            ssh_remote_endpoint("ssh://git@github.com:2222/org/repo.git"),
            Some(("github.com".to_string(), 2222))
        );
        assert_eq!(ssh_remote_endpoint("https://example.com/pass.git"), None);
    }

    #[test]
    fn github_scope_uses_only_the_ssh_authority_and_port() {
        for (url, host, port) in [
            ("git@GitHub.COM.:org/a@elsewhere.git", "github.com", 22),
            ("github.com:org/repo.git", "github.com", 22),
            ("git@github.com:org/a@[::1]:x", "github.com", 22),
            ("ssh://github.com/org/a@elsewhere.git", "github.com", 22),
            ("SSH://user%40domain@SSH.GitHub.com.:443/project", "ssh.github.com", 443),
            ("ssh://github.com@other.test/org/repo", "other.test", 22),
            ("ssh://other.test/path@github.com/repo", "other.test", 22),
            ("git@github.com.evil.test:x", "github.com.evil.test", 22),
            ("git@sub.github.com:x", "sub.github.com", 22),
            ("git@192.0.2.1:x", "192.0.2.1", 22),
            ("ssh://git@[2001:db8::1]:2222/repo", "2001:db8::1", 2222),
            ("git@[2001:db8::1]:repo", "2001:db8::1", 22),
        ] {
            assert_eq!(ssh_remote_endpoint(url), Some((host.to_string(), port)));
            let key = presented_key(host, port, "ssh-ed25519", b"other");
            assert_eq!(key.is_github, matches!(host, "github.com" | "ssh.github.com"));
            assert_eq!(
                verify_host_key("", host, &key, b"other"),
                if key.is_github {
                    RemoteHostKeyTrust::Rejected
                } else {
                    RemoteHostKeyTrust::Unknown
                }
            );
        }
        for url in [
            "ssh://github.com:0/x",
            "ssh://github.com:65536/x",
            "ssh://github.com:bad/x",
            "ssh://github.com../x",
            "ssh://[github.com]/x",
            "ssh://git@/x",
            "https://github.com/x",
        ] {
            assert_eq!(ssh_remote_endpoint(url), None);
        }
    }

    #[test]
    fn wrong_port_or_callback_host_never_enrolls() {
        for (host, port, connected) in [
            ("github.com", 443, "github.com"),
            ("ssh.github.com", 22, "ssh.github.com"),
            ("github.com", 22, "github.com.example"),
            ("github.com", 22, ""),
            ("github.com", 22, "192.0.2.1"),
            ("example.org", 22, "github.com"),
        ] {
            let key = presented_key(host, port, "ssh-ed25519", b"other");
            assert_eq!(verify_host_key("", connected, &key, b"other"), RemoteHostKeyTrust::Changed);
        }
    }

    fn hex_encode(bytes: &[u8]) -> String {
        const HEX: &[u8; 16] = b"0123456789abcdef";
        let mut out = String::with_capacity(bytes.len() * 2);
        for byte in bytes {
            out.push(HEX[(byte >> 4) as usize] as char);
            out.push(HEX[(byte & 0x0f) as usize] as char);
        }
        out
    }
}
