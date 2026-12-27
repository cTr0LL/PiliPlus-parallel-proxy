import 'dart:async';
import 'dart:io';

class SaveCancelled implements Exception {
  const SaveCancelled();
}

/// The server refused outright, so asking again would not help.
class _Refused extends HttpException {
  const _Refused(super.message);
}

final _contentRange = RegExp(r'^bytes (\d+)-\d+/(\d+|\*)$');

/// Downloads [url] into [file], continuing where it stopped if the connection
/// drops. Returns the size.
///
/// [maxAttempts] counts consecutive attempts that got no further than an earlier
/// one, so a slow but advancing download is never given up on.
Future<int> fetchToFile({
  required HttpClient client,
  required String url,
  required File file,
  Map<String, String> headers = const {},
  void Function(int received, int? total)? onProgress,
  bool Function()? isCancelled,
  Duration idleTimeout = const Duration(seconds: 45),
  Duration backoff = const Duration(seconds: 1),
  int maxAttempts = 5,
}) async {
  void checkCancelled() {
    if (isCancelled?.call() ?? false) throw const SaveCancelled();
  }

  final uri = Uri.parse(url);
  final out = await file.open(mode: FileMode.write);
  var received = 0;
  var furthest = 0;
  var failures = 0;
  try {
    while (true) {
      checkCancelled();
      try {
        final request = await client.getUrl(uri).timeout(idleTimeout);
        headers.forEach(request.headers.set);
        if (received > 0) {
          request.headers.set(HttpHeaders.rangeHeader, 'bytes=$received-');
        }
        final response = await request.close().timeout(idleTimeout);
        final status = response.statusCode;
        final int? total;
        if (status == HttpStatus.partialContent) {
          final range = _contentRange.firstMatch(
            response.headers.value(HttpHeaders.contentRangeHeader) ?? '',
          );
          if (range == null || int.parse(range[1]!) != received) {
            await response.listen(null).cancel();
            throw const HttpException('unexpected range');
          }
          total = int.tryParse(range[2]!);
        } else if (status == HttpStatus.ok) {
          if (received > 0) {
            // The server ignored the range and is sending it all again.
            received = 0;
            await out.setPosition(0);
            await out.truncate(0);
          }
          total = response.contentLength < 0 ? null : response.contentLength;
        } else {
          await response.listen(null).cancel();
          final message = 'HTTP $status';
          throw status >= 400 && status < 500 && status != 429
              ? _Refused(message)
              : HttpException(message);
        }

        await for (final data in response.timeout(idleTimeout)) {
          checkCancelled();
          await out.writeFrom(data);
          received += data.length;
          if (received > furthest) {
            furthest = received;
            failures = 0;
          }
          onProgress?.call(received, total);
        }
        if (total == null || received == total) return received;
        throw HttpException('received $received of $total bytes');
      } on SaveCancelled {
        rethrow;
      } on _Refused {
        rethrow;
      } on FileSystemException {
        rethrow; // the phone's side, e.g. storage full
      } catch (_) {
        checkCancelled();
        if (++failures >= maxAttempts) rethrow;
        await Future<void>.delayed(backoff * failures);
      }
    }
  } finally {
    await out.close();
  }
}
