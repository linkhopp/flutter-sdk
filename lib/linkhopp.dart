/// LinkHopp — Deep Linking SDK for Flutter
///
/// ```dart
/// import 'package:linkhopp/linkhopp.dart';
///
/// await LinkHopp.init(apiKey: 'YOUR_API_KEY');
///
/// // Check for a deferred deep link (once after installation)
/// final result = await LinkHopp.checkDeferredLinkResult();
/// if (result.matched) {
///   // result.link!.path ...
/// } else {
///   debugPrint('No match: ${result.message}');
/// }
///
/// // Receive live deep links
/// LinkHopp.handleLink((link) {
///   Navigator.pushNamed(context, link.path);
/// });
/// ```
library linkhopp;

export 'src/deferred_result.dart';
export 'src/linkhopp_client.dart';
export 'src/linkhopp_link.dart';
