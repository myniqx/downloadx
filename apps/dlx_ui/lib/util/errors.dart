import '../l10n/l10n.dart';
import '../models/download_info.dart';

/// What a failed download means to the person in front of it. The engine's own
/// text stays available for reports.
class Explanation {
  const Explanation(this.text, {this.newAddress = false});
  final String text;

  /// Whether another address for the same file is the way out.
  final bool newAddress;
}

/// Null when [error] is best shown as it is.
Explanation? explainError(String error) {
  bool has(String pattern) =>
      RegExp(pattern, caseSensitive: false).hasMatch(error);
  // The texts are looked up here so that the tests find them.
  if (has(r'HTTP (401|403|410)\b')) {
    return Explanation(
      tr(
        'The server refuses this link, it has probably expired. Get a new one '
        'from the page and continue with it.',
      ),
      newAddress: true,
    );
  }
  if (has(r'HTTP 404\b')) {
    return Explanation(
      tr('The file is no longer at this address.'),
      newAddress: true,
    );
  }
  if (has(r'HTTP (429|503)\b')) {
    return Explanation(
      tr(
        'The server is busy or limits how much you can download. Try again '
        'later, or with fewer connections.',
      ),
    );
  }
  if (has(r'HTTP 5\d\d\b')) {
    return Explanation(
      tr('The server has a problem. Trying again later may help.'),
    );
  }
  if (has('no space left|not enough space|errno ?= ?(28|112)\\b')) {
    return Explanation(tr('The disk is full. Free some space and try again.'));
  }
  if (has('permission denied|access is denied|read-only file system')) {
    return Explanation(
      tr('dlx may not write to this folder. Choose another one in Options.'),
    );
  }
  if (has('failed host lookup|network is unreachable|no route to host')) {
    return Explanation(
      tr(
        'The server was not found. Check your internet connection and the '
        'address.',
      ),
    );
  }
  if (has('handshake|certificate')) {
    return Explanation(tr('A secure connection to the server failed.'));
  }
  if (has(
    'connection refused|connection reset|connection closed|timed? ?out',
  )) {
    return Explanation(
      tr('The connection was lost or the server does not answer.'),
    );
  }
  return null;
}

/// Why [info] failed, in words for people.
String failureText(DownloadInfo info) {
  final error = info.error;
  if (error == null) return tr('Download failed');
  return explainError(error)?.text ?? tr(error);
}
