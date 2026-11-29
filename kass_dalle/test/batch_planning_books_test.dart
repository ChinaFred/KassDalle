import 'package:flutter_test/flutter_test.dart';
import 'package:kass_dalle/features/books/domain/book.dart';
import 'package:kass_dalle/features/planning/presentation/batch_planning_screen.dart';
import 'package:kass_dalle/features/recipes/domain/recipe.dart';

Recipe _recipe(String id, String? bookId) => Recipe(
  id: id,
  titre: 'Recette $id',
  langue: 'fr',
  rawCooklang: '',
  imageUrls: const [],
  reviewStatus: ReviewStatus.validated,
  tags: const RecipeTags(),
  ingredientsIndex: const [],
  createdBy: 'marie',
  createdAt: DateTime(2026, 1, 1),
  updatedAt: DateTime(2026, 1, 1),
  bookId: bookId,
);

Book _book(String id, String titre) => Book(
  id: id,
  titre: titre,
  auteur: 'Kassbi',
  langue: 'fr',
  tags: const [],
  createdBy: 'uid',
  createdAt: DateTime(2026, 1, 1),
  updatedAt: DateTime(2026, 1, 1),
);

void main() {
  group('booksForPool', () {
    test('un livre connu porte son titre, triés par titre', () {
      final books = booksForPool(
        recipes: [_recipe('1', 'b2'), _recipe('2', 'b1'), _recipe('3', 'b1')],
        knownBooks: [_book('b1', 'Zèbre'), _book('b2', 'Abricot')],
      );
      expect(books.map((b) => b.titre), ['Abricot', 'Zèbre']);
    });

    test("un livre sans titre connu n'affiche jamais son identifiant", () {
      final books = booksForPool(
        recipes: [_recipe('1', 'xY12abCD34efGH56ijKL')],
        knownBooks: const [],
      );
      expect(books.single.id, 'xY12abCD34efGH56ijKL');
      expect(books.single.titre, kUnknownBookTitle);
    });

    test('un titre vide est traité comme inconnu', () {
      final books = booksForPool(
        recipes: [_recipe('1', 'b1')],
        knownBooks: [_book('b1', '  ')],
      );
      expect(books.single.titre, kUnknownBookTitle);
    });

    test('les recettes sans livre sont ignorées', () {
      expect(
        booksForPool(
          recipes: [_recipe('1', null), _recipe('2', '')],
          knownBooks: const [],
        ),
        isEmpty,
      );
    });
  });
}
