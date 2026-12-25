// The fakes sit below the firebase plugins, so StorageService runs unchanged.
// ignore_for_file: depend_on_referenced_packages

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:firebase_storage_platform_interface/firebase_storage_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:life_shared/life_shared.dart';

const _uid = 'uploader-uid';
const _key = 'document-key';
final RootStorageName _root = RootStorageName.values.first;

void main() {
  final auth = _FakeAuth();
  final storage = _FakeStorage();
  late Directory directory;

  setUpAll(() {
    FirebasePlatform.instance = _FakeCore();
    FirebaseAuthPlatform.instance = auth;
    FirebaseStoragePlatform.instance = storage;
  });

  setUp(() {
    directory = Directory.systemTemp.createTempSync('storage_service_test');
    auth.uid = _uid;
    storage
      ..puts.clear()
      ..error = null
      ..hangs = false;
  });

  tearDown(() => directory.deleteSync(recursive: true));

  const service = StorageService(timeoutDuration: Duration(milliseconds: 200));

  Future<StorageResult<String>> uploadFile(
    Uint8List bytes, {
    StorageTypes type = StorageTypes.pdf,
    FileSizes size = FileSizes.medium,
  }) {
    final file = File('${directory.path}/document')..writeAsBytesSync(bytes);
    return service.uploadFile(
      root: _root,
      key: _key,
      file: file,
      type: type,
      size: size,
    );
  }

  Future<StorageResult<String>> uploadFileBytes(
    Uint8List bytes, {
    StorageTypes type = StorageTypes.pdf,
    FileSizes size = FileSizes.medium,
  }) {
    return service.uploadFileBytes(
      root: _root,
      key: _key,
      fileBytes: bytes,
      type: type,
      size: size,
    );
  }

  // The same expectations run against both methods, so they cannot drift apart.
  final uploads =
      <
        String,
        Future<StorageResult<String>> Function(
          Uint8List bytes, {
          StorageTypes type,
          FileSizes size,
        })
      >{
        'uploadFile': uploadFile,
        'uploadFileBytes': uploadFileBytes,
      };

  for (final MapEntry(key: name, value: upload) in uploads.entries) {
    group(name, () {
      test('stores the content at root/key and returns that path', () async {
        final bytes = Uint8List.fromList([1, 2, 3]);

        final result = await upload(bytes);

        final path = '${_root.name}/$_key';
        expect(result.dataOrNull, path);
        expect(storage.puts.single.path, path);
        expect(storage.puts.single.bytes, bytes);
      });

      test('sends ownerUid and the content type of the document', () async {
        await upload(Uint8List(1));
        await upload(Uint8List(1), type: StorageTypes.image);

        expect(
          storage.puts.map((put) => put.metadata.contentType),
          ['application/pdf', 'image/jpeg'],
        );
        for (final put in storage.puts) {
          expect(
            put.metadata.customMetadata,
            {StorageService.ownerUidKey: _uid},
          );
        }
      });

      test('accepts exactly the limit and rejects one byte more', () async {
        final limit = FileSizes.small.toByte;

        final accepted = await upload(Uint8List(limit), size: FileSizes.small);
        final rejected = await upload(
          Uint8List(limit + 1),
          size: FileSizes.small,
        );

        expect(accepted, isA<FirebaseSuccess<String, StorageError>>());
        _expectFailure(
          rejected,
          StorageError.sizeLimit,
          '${limit + 1} bytes is bigger than $limit bytes',
        );
        expect(storage.puts, hasLength(1));
      });

      test('limits to FileSizes.medium by default', () async {
        final result = await switch (name) {
          'uploadFile' => service.uploadFile(
            root: _root,
            key: _key,
            file: File('${directory.path}/large')
              ..writeAsBytesSync(Uint8List(FileSizes.medium.toByte + 1)),
          ),
          _ => service.uploadFileBytes(
            root: _root,
            key: _key,
            fileBytes: Uint8List(FileSizes.medium.toByte + 1),
          ),
        };

        expect((result as FirebaseFailure).error, StorageError.sizeLimit);
      });

      test('rejects a signed-out upload without a request', () async {
        auth.uid = null;

        _expectFailure(
          await upload(Uint8List(1)),
          StorageError.unauthorized,
          'Upload requires a signed-in user',
        );
        expect(storage.puts, isEmpty);
      });

      test('checks the size before the signed-in user', () async {
        auth.uid = null;

        final result = await upload(
          Uint8List(FileSizes.small.toByte + 1),
          size: FileSizes.small,
        );

        expect((result as FirebaseFailure).error, StorageError.sizeLimit);
        expect(storage.puts, isEmpty);
      });

      test('uploads an empty document', () async {
        final result = await upload(Uint8List(0));

        expect(result, isA<FirebaseSuccess<String, StorageError>>());
        expect(storage.puts.single.bytes, isEmpty);
      });

      test('maps firebase errors, unknown errors and timeouts', () async {
        storage.error = FirebaseException(
          plugin: 'firebase_storage',
          code: 'quota-exceeded',
          message: 'full',
        );
        _expectFailure(
          await upload(Uint8List(1)),
          StorageError.quotaExceeded,
          'full',
        );

        storage.error = StateError('broken');
        _expectFailure(
          await upload(Uint8List(1)),
          StorageError.unknown,
          'Bad state: broken',
        );

        storage
          ..error = null
          ..hangs = true;
        final result = await upload(Uint8List(1));
        expect((result as FirebaseFailure).error, StorageError.timeout);
      });
    });
  }
}

void _expectFailure(
  StorageResult<String> result,
  StorageError error,
  String message,
) {
  expect(
    result,
    isA<FirebaseFailure<String, StorageError>>()
        .having((failure) => failure.error, 'error', error)
        .having((failure) => failure.message, 'message', message),
  );
}

final class _FakeCore extends FirebasePlatform {
  @override
  FirebaseAppPlatform app([String name = defaultFirebaseAppName]) {
    return FirebaseAppPlatform(
      name,
      const FirebaseOptions(
        apiKey: 'key',
        appId: 'app',
        messagingSenderId: 'sender',
        projectId: 'project',
        storageBucket: 'bucket',
      ),
    );
  }
}

final class _FakeAuth extends FirebaseAuthPlatform {
  String? uid;

  @override
  FirebaseAuthPlatform delegateFor({required Object app}) => this;

  @override
  FirebaseAuthPlatform setInitialValues({
    InternalUserDetails? currentUser,
    String? languageCode,
  }) => this;

  @override
  UserPlatform? get currentUser {
    final uid = this.uid;
    return uid == null ? null : _FakeUser(this, uid);
  }
}

final class _FakeUser extends UserPlatform {
  _FakeUser(FirebaseAuthPlatform auth, String uid)
    : super(
        auth,
        _FakeMultiFactor(auth),
        InternalUserDetails(
          userInfo: InternalUserInfo(
            uid: uid,
            isAnonymous: false,
            isEmailVerified: true,
          ),
          providerData: [],
        ),
      );
}

final class _FakeMultiFactor extends MultiFactorPlatform {
  _FakeMultiFactor(super.auth);
}

typedef _Put = ({String path, Uint8List bytes, SettableMetadata metadata});

final class _FakeStorage extends FirebaseStoragePlatform {
  _FakeStorage() : super(bucket: 'bucket');

  final List<_Put> puts = [];
  Object? error;
  bool hangs = false;

  @override
  FirebaseStoragePlatform delegateFor({
    required Object app,
    required String bucket,
  }) => this;

  @override
  ReferencePlatform ref(String path) => _FakeReference(this, path);

  TaskPlatform put(String path, Uint8List bytes, SettableMetadata? metadata) {
    puts.add((path: path, bytes: bytes, metadata: metadata!));
    return _FakeTask(this, _FakeReference(this, path));
  }
}

final class _FakeReference extends ReferencePlatform {
  _FakeReference(_FakeStorage super.storage, super.path) : _storage = storage;

  final _FakeStorage _storage;

  @override
  TaskPlatform putData(Uint8List data, [SettableMetadata? metadata]) =>
      _storage.put(fullPath, data, metadata);

  @override
  TaskPlatform putFile(File file, [SettableMetadata? metadata]) =>
      _storage.put(fullPath, file.readAsBytesSync(), metadata);
}

final class _FakeTask extends TaskPlatform {
  _FakeTask(this._storage, this._reference);

  final _FakeStorage _storage;
  final ReferencePlatform _reference;

  @override
  TaskSnapshotPlatform get snapshot => _FakeSnapshot(_reference);

  @override
  Future<TaskSnapshotPlatform> get onComplete {
    if (_storage.hangs) return Completer<TaskSnapshotPlatform>().future;
    final error = _storage.error;
    return error == null ? Future.value(snapshot) : Future.error(error);
  }
}

final class _FakeSnapshot extends TaskSnapshotPlatform {
  _FakeSnapshot(this.ref) : super(TaskState.success, const {});

  @override
  final ReferencePlatform ref;
}
