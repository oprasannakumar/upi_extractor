import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:upi_extractor/services/share_extraction_queue.dart';

void main() {
  test('ShareExtractionQueue processes image A uninterrupted and runs B, C in FIFO order', () async {
    final queue = ShareExtractionQueue();
    final events = <String>[];
    final gateA = Completer<void>();

    Future<void> processor(String path) async {
      events.add('start:$path');
      if (path == 'image_a.png') {
        await gateA.future;
      }
      events.add('done:$path');
    }

    // 1. User shares Image A
    queue.enqueue(['image_a.png'], processor);
    await Future<void>.delayed(Duration.zero);

    expect(queue.isProcessing, isTrue);
    expect(queue.activePath, 'image_a.png');
    expect(queue.pendingCount, 0);

    // 2. While Image A is still extracting, user shares Image B and Image C
    queue.enqueue(['image_b.png'], processor);
    queue.enqueue(['image_c.png'], processor);

    expect(queue.isProcessing, isTrue);
    expect(queue.activePath, 'image_a.png');
    expect(queue.pendingCount, 2);
    expect(events, ['start:image_a.png']);

    // 3. Image A finishes -> B and C drain sequentially in FIFO order
    gateA.complete();
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(queue.isProcessing, isFalse);
    expect(queue.pendingCount, 0);
    expect(events, [
      'start:image_a.png',
      'done:image_a.png',
      'start:image_b.png',
      'done:image_b.png',
      'start:image_c.png',
      'done:image_c.png',
    ]);
  });

  test('ShareExtractionQueue continues draining remaining items if one item throws', () async {
    final queue = ShareExtractionQueue();
    final completed = <String>[];

    queue.enqueue(['bad.png', 'good.png'], (path) async {
      if (path == 'bad.png') {
        throw Exception('OCR failed');
      }
      completed.add(path);
    });

    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(queue.isProcessing, isFalse);
    expect(queue.pendingCount, 0);
    expect(completed, ['good.png']);
  });
}
