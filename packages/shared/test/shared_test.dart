import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:test/test.dart';

void main() {
  group('IsbnUtils', () {
    test('validates and converts ISBN-10 and ISBN-13', () {
      expect(IsbnUtils.isValidIsbn10('0-306-40615-2'), isTrue);
      expect(IsbnUtils.isValidIsbn13('978-0-306-40615-7'), isTrue);
      expect(IsbnUtils.toIsbn13('0-306-40615-2'), equals('9780306406157'));
      expect(IsbnUtils.isValidIsbn10('0306406153'), isFalse);
    });
  });

  group('SnippetMatcher', () {
    test('matches physical snippet across curly quotes and line breaks', () {
      const virtualText =
          'Chapter 1.\n\n“It is a truth universally acknowledged,\nthat a single man in possession of a good fortune, must be in want of a wife.”';
      final match = SnippetMatcher.findMatch(
        virtualText,
        '"truth universally acknowledged, that a single man"',
      );
      expect(match, isNotNull);
      expect(
        match!.matchedText,
        contains('truth universally acknowledged'),
      );
      expect(
        virtualText.substring(0, match.endOffset),
        endsWith('that a single man'),
      );
    });
  });

  group('DTO serialization', () {
    test('round-trips Book with currentBookmark', () {
      final now = DateTime.utc(2026, 12, 9, 16, 0);
      final bookmark = Bookmark(
        id: 'bm-1',
        userId: UserAccount.localOwnerId,
        bookId: 'book-1',
        pageNumber: 120,
        progressFraction: 0.4,
        isCurrent: true,
        createdAt: now,
        updatedAt: now,
      );
      final book = Book(
        id: 'book-1',
        userId: UserAccount.localOwnerId,
        title: 'The Design of Everyday Things',
        authors: const ['Don Norman'],
        totalPages: 300,
        medium: BookMedium.physical,
        status: ReadingStatus.reading,
        createdAt: now,
        updatedAt: now,
        currentBookmark: bookmark,
      );

      final decoded = Book.fromJson(book.toJson());
      expect(decoded.id, equals('book-1'));
      expect(decoded.userId, equals(UserAccount.localOwnerId));
      expect(decoded.currentBookmark?.pageNumber, equals(120));
      expect(decoded.progressFraction, closeTo(0.4, 0.0001));
    });
  });
}
