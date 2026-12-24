import 'package:path/path.dart' as p;

/// The Client's classification of the files the Agent hides or redacts.
///
/// The Agent owns the rule in
/// `agent/lib/capabilities/runtime/workspace_tools/workspace_file_content_policy.dart`
/// and `.../project_env_redactor.dart`. The Agent must not change and the
/// Client cannot import Agent code, so this mirror exists only so the direct
/// disk read can skip those files and keep today's Agent path. It is a
/// conservative classification, never a redactor, and
/// `test/guards/workspace_secret_rule_parity_guard_test.dart` parses the
/// Agent's own source and fails on any difference, so the copy cannot drift.

/// Basenames that always hold credentials or a private key.
const Set<String> workspaceCredentialFileNames = {
  '.netrc',
  '.git-credentials',
  '.npmrc',
  '.pypirc',
  '.htpasswd',
  '.pgpass',
  'id_rsa',
  'id_dsa',
  'id_ecdsa',
  'id_ed25519',
  'credentials',
  'credentials.json',
  'service-account.json',
};

/// Suffixes whose content is a key, a certificate bundle or a key store.
const Set<String> workspaceCredentialFileSuffixes = {
  '.pem',
  '.key',
  '.p12',
  '.pfx',
  '.jks',
  '.keystore',
  '.kdbx',
  '.ppk',
};

/// Path fragments of credential stores that live in fixed OS locations.
const List<String> workspaceCredentialPathFragments = [
  '/.ssh/',
  '/.gnupg/',
  '/.aws/credentials',
  '/.docker/config.json',
  '/.kube/config',
  '/.config/gcloud/',
  '/.config/gh/hosts.yml',
];

/// Exact project environment template names that hold no real values.
const Set<String> workspaceProjectEnvTemplateNames = {
  '.env.example',
  '.env.sample',
  '.env.template',
  '.env.dist',
  '.env.defaults',
};

/// The private-key marker the Agent refuses anywhere in admitted text.
const String workspacePrivateKeyMarker = r'-----BEGIN [A-Z0-9 ]*PRIVATE KEY( BLOCK)?-----';

final RegExp _privateKeyBlock = RegExp(workspacePrivateKeyMarker);

/// Whether [relativePath] names a known credential or private-key file.
bool isCredentialWorkspacePath(String relativePath) {
  final name = p.basename(relativePath).toLowerCase();
  if (workspaceCredentialFileNames.contains(name)) return true;
  for (final suffix in workspaceCredentialFileSuffixes) {
    if (name.endsWith(suffix)) return true;
  }
  final normalized = relativePath.replaceAll('\\', '/').toLowerCase();
  final padded = normalized.startsWith('/') ? normalized : '/$normalized';
  for (final fragment in workspaceCredentialPathFragments) {
    if (padded.contains(fragment)) return true;
  }
  return false;
}

/// Whether [relativePath] names a project environment file with real values.
bool isProjectEnvWorkspacePath(String relativePath) {
  final name = p.basename(relativePath).toLowerCase();
  if (workspaceProjectEnvTemplateNames.contains(name)) return false;
  return name == '.env' || name == '.envrc' || name.startsWith('.env.') || name.endsWith('.env');
}

/// Whether [text] carries a known private-key marker anywhere in it.
bool containsPrivateKeyMarker(String text) => _privateKeyBlock.hasMatch(text);

/// Files the Agent hides, redacts or refuses; direct reads must not serve them.
bool isSensitiveWorkspacePath(String relativePath) =>
    isCredentialWorkspacePath(relativePath) || isProjectEnvWorkspacePath(relativePath);
