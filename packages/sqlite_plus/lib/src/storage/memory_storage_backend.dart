import 'dart:typed_data';

import 'storage_backend.dart';

/// A private, non-durable byte store. Not a SQLite database or transaction pager.
final class MemoryStorageBackend implements StorageBackend {
  Uint8List _bytes = Uint8List(0);
  bool _closed = false;
  int _mutationCount = 0;

  /// Incremented on every [write], [truncate], or [close] so trusted readers
  /// can safely invalidate cached page metadata without defensive copying.
  int get mutationCount => _mutationCount;

  /// Zero-copy read-only slice over private backing bytes for trusted pagers.
  ///
  /// Callers MUST NOT mutate the returned view.
  Uint8List viewRange(int offset, int size) {
    _ensureOpen();
    _checkOffset(offset);
    final end = offset + size;
    if (end > _bytes.length) {
      throw const FormatException('Truncated database read');
    }
    return Uint8List.sublistView(_bytes, offset, end);
  }

  void _ensureOpen() {
    if (_closed) throw StateError('Storage is closed');
  }

  void _checkOffset(int offset) {
    if (offset < 0) throw RangeError.value(offset, 'offset');
  }

  @override
  Future<int> read(int offset, Uint8List buffer) async {
    _ensureOpen();
    _checkOffset(offset);
    if (offset >= _bytes.length) return 0;
    final count = buffer.length < _bytes.length - offset
        ? buffer.length
        : _bytes.length - offset;
    buffer.setRange(0, count, _bytes, offset);
    return count;
  }

  @override
  Future<void> write(int offset, Uint8List bytes) async {
    _ensureOpen();
    _checkOffset(offset);
    final end = offset + bytes.length;
    if (end < offset) throw RangeError('Invalid write range');
    if (end > _bytes.length) {
      final grown = Uint8List(end);
      grown.setRange(0, _bytes.length, _bytes);
      _bytes = grown;
    }
    _bytes.setRange(offset, end, bytes);
    _mutationCount++;
  }

  @override
  Future<void> truncate(int size) async {
    _ensureOpen();
    if (size < 0) throw RangeError.value(size, 'size');
    final resized = Uint8List(size);
    final copied = size < _bytes.length ? size : _bytes.length;
    resized.setRange(0, copied, _bytes);
    _bytes = resized;
    _mutationCount++;
  }

  @override
  Future<int> length() async {
    _ensureOpen();
    return _bytes.length;
  }

  @override
  Future<void> sync() async {
    _ensureOpen();
  }

  @override
  Future<void> close() async {
    _closed = true;
    _bytes = Uint8List(0);
    _mutationCount++;
  }
}

/// Read-only view of an existing image. Reads alias [bytes]; close does not
/// release or clear that buffer. Writes and truncation fail.
final class ByteImageStorage implements StorageBackend {
  ByteImageStorage(this.bytes, {this.immutable = false});
  final Uint8List bytes;

  /// True when the caller guarantees [bytes] will never be mutated externally
  /// while this storage is open, allowing pagers to cache decoded headers.
  final bool immutable;
  bool _closed = false;

  void _ensureOpen() {
    if (_closed) throw StateError('Storage is closed');
  }

  void _checkOffset(int offset) {
    if (offset < 0) throw RangeError.value(offset, 'offset');
  }

  @override
  Future<int> read(int offset, Uint8List buffer) async {
    _ensureOpen();
    _checkOffset(offset);
    if (offset >= bytes.length) return 0;
    final count = buffer.length < bytes.length - offset
        ? buffer.length
        : bytes.length - offset;
    buffer.setRange(0, count, bytes, offset);
    return count;
  }

  @override
  Future<void> write(int offset, Uint8List bytes) async {
    _ensureOpen();
    _checkOffset(offset);
    throw StateError('Read-only image view');
  }

  @override
  Future<void> truncate(int size) async {
    _ensureOpen();
    if (size < 0) throw RangeError.value(size, 'size');
    throw StateError('Read-only image view');
  }

  @override
  Future<int> length() async {
    _ensureOpen();
    return bytes.length;
  }

  @override
  Future<void> sync() async {
    _ensureOpen();
  }

  @override
  Future<void> close() async {
    _closed = true;
  }
}
