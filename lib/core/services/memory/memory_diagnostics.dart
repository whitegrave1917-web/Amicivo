import 'dart:async';
import 'dart:io';
import 'package:dio/dio.dart' show DioException;
import '../api/request_timeout.dart';
import '../network/dio_http_client.dart';

// Never persist a raw URL, exception message, server body or user input.
String recallFailure(Object error) {
  if (error is TransportClientException) return recallFailure(error.cause);
  if (error is TimeoutException || error is RequestTimeoutException) {
    return 'timeout';
  }
  if (error is HandshakeException) return 'TLS';
  if (error is SocketException) {
    return 'network ${error.osError?.errorCode ?? ''}'.trim();
  }
  if (error is FormatException) return 'invalidResponse';
  if (error is DioException) {
    final status = error.response?.statusCode;
    return status == null ? 'network ${error.type.name}' : 'HTTP $status';
  }
  final code = RegExp(
    r'\bHTTP(?:/\d(?:\.\d)?)?\s+(\d{3})\b',
    caseSensitive: false,
  ).firstMatch(error.toString())?.group(1);
  if (code != null) return 'HTTP $code';
  return error.runtimeType.toString();
}

typedef VectorScore = ({String id, double score});

class VectorScan {
  const VectorScan(this.threshold, this.scores, this.limit);
  final double threshold;
  final List<VectorScore> scores;
  final int limit;

  Map<String, Object?> toJson({required bool detailed}) => {
    'threshold': threshold,
    'count': scores.length,
    'limit': limit,
    'passed': scores.where((e) => e.score >= threshold).length,
    if (scores.isNotEmpty) ...{
      'max': scores.first.score,
      'mean': scores.fold<double>(0, (sum, e) => sum + e.score) / scores.length,
    },
    if (detailed)
      'scores': [
        for (final e in scores) [e.id, e.score],
      ],
  };
}
