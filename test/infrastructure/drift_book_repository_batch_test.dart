import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pureread/application/core_providers.dart';
import 'package:pureread/domain/domain.dart';
import 'package:pureread/infrastructure/database/database.dart';

void main() {
  group('DriftBookRepository BookRepositoryExtension', () {
    late AppDatabase db;
    late DriftBookRepository repo;

    setUp(() {
      db = AppDatabase.inMemory();
      repo = DriftBookRepository(db);
    });

    tearDown(() async {
      await db.close();
    });

    Book makeBook(String id, {String? groupId}) {
      final now = DateTime.utc(2026, 12, 1);
      return Book(
        id: id,
        providerType: ProviderType.localTxt,
        title: 'Book $id',
        groupId: groupId,
        createdAt: now,
        updatedAt: now,
      );
    }

    test('implements BookRepositoryExtension and loads all progress in one query', () async {
      expect(repo, isA<BookRepositoryExtension>());
      expect(await repo.listAllProgress(), isEmpty);

      final now = DateTime.utc(2026, 12, 1, 12);
      await repo.saveBook(makeBook('b1'));
      await repo.saveBook(makeBook('b2'));
      await repo.saveBook(makeBook('b3'));

      final p1 = ReadingProgress(
        bookId: 'b1',
        chapterIndex: 3,
        charOffset: 120,
        progressPercent: 0.25,
        updatedAt: now,
      );
      final p3 = ReadingProgress(
        bookId: 'b3',
        chapterIndex: 9,
        charOffset: 450,
        progressPercent: 0.75,
        updatedAt: now,
      );
      await repo.saveProgress(p1);
      await repo.saveProgress(p3);

      final all = await repo.listAllProgress();
      expect(all.keys, unorderedEquals(<String>['b1', 'b3']));
      expect(all['b1'], equals(p1));
      expect(all['b3'], equals(p3));
    });

    test('batch deleteBooks cascades chapters/progress/bookmarks and handles >500 IDs', () async {
      final now = DateTime.utc(2026, 12, 1);
      await repo.deleteBooks(const <String>[]);

      // Seed 520 books to exercise multi-chunk SQLite IN batching plus 1 survivor.
      final batchIds = List<String>.generate(520, (i) => 'del_$i');
      for (final id in batchIds) {
        await repo.saveBook(makeBook(id));
      }
      await repo.saveBook(makeBook('keep_me'));

      await repo.replaceChapters('del_0', <ChapterMeta>[
        ChapterMeta(bookId: 'del_0', chapterIndex: 0, title: 'C1', updatedAt: now),
      ]);
      await repo.saveProgress(
        ReadingProgress(bookId: 'del_0', chapterIndex: 0, updatedAt: now),
      );
      await repo.saveBookmark(
        Bookmark(
          id: 'bm_0',
          bookId: 'del_0',
          chapterIndex: 0,
          charOffset: 10,
          excerpt: 'x',
          createdAt: now,
        ),
      );
      await repo.saveProgress(
        ReadingProgress(bookId: 'keep_me', chapterIndex: 2, updatedAt: now),
      );

      await repo.deleteBooks(batchIds);

      final remaining = await repo.listBooks();
      expect(remaining.map((b) => b.id).toList(), <String>['keep_me']);
      expect(await repo.listChapters('del_0'), isEmpty);
      expect(await repo.getProgress('del_0'), isNull);
      expect(await repo.listBookmarks('del_0'), isEmpty);
      expect((await repo.listAllProgress()).keys, <String>['keep_me']);
    });

    test('batch moveBooksToGroup updates groupId, supports ungrouping, and handles >500 IDs', () async {
      final now = DateTime.utc(2026, 12, 1);
      await repo.moveBooksToGroup(const <String>[], 'default');

      await repo.saveGroup(
        BookGroup(
          id: 'grp_a',
          name: 'Group A',
          sortOrder: 1,
          createdAt: now,
          updatedAt: now,
        ),
      );

      final ids = List<String>.generate(520, (i) => 'mv_$i');
      for (final id in ids) {
        await repo.saveBook(makeBook(id));
      }
      await repo.saveBook(makeBook('stay_default', groupId: 'default'));

      await repo.moveBooksToGroup(ids, 'grp_a');
      final moved = await repo.listBooks(groupId: 'grp_a');
      expect(moved, hasLength(520));
      expect((await repo.getBookById('stay_default'))?.groupId, 'default');

      // Ungroup batch (groupId == null)
      await repo.moveBooksToGroup(ids.take(10).toList(), null);
      expect((await repo.listBooks(groupId: 'grp_a')), hasLength(510));
      expect((await repo.getBookById('mv_0'))?.groupId, isNull);

      // Unknown foreign-key group maps to DatabaseFailure and rolls back.
      await expectLater(
        () => repo.moveBooksToGroup(<String>['stay_default'], 'missing_group'),
        throwsA(isA<DatabaseFailure>()),
      );
      expect((await repo.getBookById('stay_default'))?.groupId, 'default');
    });
  });

  group('InMemory providers BookRepositoryExtension & StreamController disposal', () {
    test('supports extension methods and closes stream controllers on container dispose', () async {
      final container = ProviderContainer();
      final repo = container.read(bookRepositoryProvider);
      final themeRepo = container.read(themeRepositoryProvider);
      expect(repo, isA<BookRepositoryExtension>());
      final ext = repo as BookRepositoryExtension;

      final now = DateTime.utc(2026, 12, 1);
      await repo.saveBook(
        Book(
          id: 'm1',
          providerType: ProviderType.localTxt,
          title: 'M1',
          createdAt: now,
          updatedAt: now,
        ),
      );
      await repo.saveBook(
        Book(
          id: 'm2',
          providerType: ProviderType.localTxt,
          title: 'M2',
          createdAt: now,
          updatedAt: now,
        ),
      );
      await repo.saveProgress(
        ReadingProgress(bookId: 'm1', chapterIndex: 4, updatedAt: now),
      );

      final progress = await ext.listAllProgress();
      expect(progress['m1']?.chapterIndex, 4);

      await ext.moveBooksToGroup(const <String>['m1', 'm2'], 'grp_x');
      expect((await repo.getBookById('m1'))?.groupId, 'grp_x');
      await ext.moveBooksToGroup(const <String>['m1'], null);
      expect((await repo.getBookById('m1'))?.groupId, isNull);

      await ext.deleteBooks(const <String>['m1', 'm2']);
      expect(await repo.listBooks(), isEmpty);

      final booksDone = expectLater(repo.watchBooks().drain<void>(), completes);
      final themesDone = expectLater(
        themeRepo.watchThemes().drain<void>(),
        completes,
      );
      container.dispose();
      await booksDone;
      await themesDone;
    });
  });
}
