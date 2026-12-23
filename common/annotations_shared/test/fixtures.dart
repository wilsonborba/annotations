import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:annotations_shared/domain/services/annotations_service.dart';
import 'package:annotations_shared/dal/remote/api_adapter.dart';
import 'package:annotations_shared/domain/models/stroke_samples_codec.dart';

AnnotationsService fixtureService({
  Future<http.Response> Function(http.Request)? handler,
  Future<http.Response> Function(http.Request)? releaseHandler,
}) => AnnotationsService(
  api: ApiAdapter(
    base: 'http://annotations.test',
    client: MockClient((request) async {
      if (request.url.path == '/downloads/android' ||
          request.url.path == '/downloads/linux-x64' ||
          request.url.path == '/downloads/macos/installer' ||
          request.url.path == '/downloads/ios') {
        if (releaseHandler != null) return releaseHandler(request);
        return http.Response(
          jsonEncode({'available': false}),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      if (handler != null) return handler(request);
      return http.Response(
        jsonEncode(
          request.url.path == '/catalog'
              ? {'topics': [], 'channels': [], 'languages': []}
              : {'items': []},
        ),
        200,
        headers: {'content-type': 'application/json'},
      );
    }),
  ),
);

/// The decoded compact sample columns of a stored stroke (annotations#19).
SampleColumns cols(Object? samples) => SampleCodec.decodeJson(samples as Map);
