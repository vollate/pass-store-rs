import 'package:flutter/widgets.dart';

import 'app/pars_bootstrap.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const ParsBootstrapApp());
}
