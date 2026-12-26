// Copied to the released spb_api package by the foundation sse gate.
import 'dart:convert';
import 'dart:io';

import 'package:spb_models/spb_models.dart';
import 'package:test/test.dart';

import 'sse_end_to_end_test.dart' as wire;

void main() {
  test(
    'released SSE client and model consume current Go cursor replay',
    () async {
      final bytes = await File(Platform.environment['SPB_TEST_WIRE']!)
          .readAsBytes();
      final server = await wire.startSseServer((write) async => write(bytes));
      addTearDown(server.close);
      final client = wire.makeClient(server.baseUrl);
      addTearDown(client.close);
      final pending = wire.collect(client, 2);
      await client.connect(path: '/u1/chat/stream', initialCursor: 'release-0');
      final frames = await pending;
      expect(frames.map((f) => f.event), ['message', 'done']);
      final events = frames
          .map(
            (f) =>
                ChatEvent.fromJson(jsonDecode(f.data) as Map<String, dynamic>),
          )
          .toList();
      expect(events.map((e) => e.eventId), ['release-1', 'release-2']);
      expect(events.map((e) => e.globalSeq), [2, 3]);
      expect(events.map((e) => e.eventType), ['message', 'done']);
      expect(
        events.every(
          (e) =>
              e.userId == 'u1' && e.groupId == 'grp-s' && e.turnId == 'turn-s',
        ),
        isTrue,
      );
      expect(events.first.payload?['content'], '兼容样例');
      expect(events.last.payload?['status'], 'completed');
      expect(server.requests.single.uri.queryParameters['cursor'], 'release-0');
    },
  );
}
