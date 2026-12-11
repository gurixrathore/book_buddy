import 'package:book_buddy_shared/book_buddy_shared.dart';
import 'package:test/test.dart';

void main() {
  test('IdeaSearchResponse round-trips through JSON', () {
    final now = DateTime.utc(2026, 12, 1);
    final response = IdeaSearchResponse(
      query: 'survivorship bias',
      semantic: true,
      includeUnread: false,
      hiddenUnreadCount: 2,
      indexStatus: const IdeaIndexStatus(
        totalPieces: 10,
        embeddedPieces: 4,
        indexing: true,
      ),
      results: [
        IdeaBookResult(
          book: Book(
            id: '11111111-1111-4111-8111-111111111111',
            userId: UserAccount.localOwnerId,
            title: 'Planes',
            authors: const ['A. Wald'],
            medium: BookMedium.ebook,
            status: ReadingStatus.reading,
            createdAt: now,
            updatedAt: now,
          ),
          relevance: 1,
          hiddenUnreadCount: 2,
          matches: const [
            IdeaMatch(
              sourceType: IdeaSourceType.passage,
              snippet: 'Only the planes that came back were studied.',
              relevance: 0.8,
              matchedBy: IdeaMatchKind.both,
              chapterIndex: 3,
              chapterTitle: 'Chapter 4',
              startCharOffset: 100,
              endCharOffset: 2400,
            ),
          ],
        ),
      ],
    );
    final back = IdeaSearchResponse.fromJson(response.toJson());
    expect(back.toJson(), response.toJson());
    expect(
      back.results.single.matches.single.sourceType.wireValue,
      'virtual_chunk',
    );
    expect(back.indexStatus.progress, 0.4);
    expect(back.indexStatus.complete, isFalse);
    expect(IdeaSourceType.fromWire('annotation'), IdeaSourceType.annotation);
  });
}
