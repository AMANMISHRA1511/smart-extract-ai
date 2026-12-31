import 'package:google_sign_in/google_sign_in.dart';

const _serverClientId = String.fromEnvironment('GOOGLE_SERVER_CLIENT_ID');
const _iosClientId = String.fromEnvironment('GOOGLE_IOS_CLIENT_ID');

Future<Map<String, String>> signInWithGoogle() async {
  final google = GoogleSignIn.instance;
  await google.initialize(
    serverClientId: _serverClientId.isEmpty ? null : _serverClientId,
    clientId: _iosClientId.isEmpty ? null : _iosClientId,
  );
  if (!google.supportsAuthenticate()) {
    throw StateError('Google sign-in is unavailable on this device.');
  }
  final account = await google.authenticate();
  final token = account.authentication.idToken;
  if (account.id.isEmpty || token == null || token.isEmpty) {
    throw StateError('Google did not return a verified account token.');
  }
  return {
    'id': account.id,
    'email': account.email,
    'name': account.displayName ?? '',
    'id_token': token,
  };
}

Future<Map<String, String>?> restoreGoogleSession() async {
  try {
    final google = GoogleSignIn.instance;
    await google.initialize(
      serverClientId: _serverClientId.isEmpty ? null : _serverClientId,
      clientId: _iosClientId.isEmpty ? null : _iosClientId,
    );
    final account = await google.attemptLightweightAuthentication();
    if (account == null || account.id.isEmpty) return null;
    return {
      'id': account.id,
      'email': account.email,
      'name': account.displayName ?? '',
      'id_token': account.authentication.idToken ?? '',
    };
  } catch (_) {
    return null;
  }
}

Future<void> signOutGoogle() => GoogleSignIn.instance.signOut();
