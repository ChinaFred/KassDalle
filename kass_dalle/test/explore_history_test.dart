import 'package:flutter_test/flutter_test.dart';
import 'package:kass_dalle/features/recipes/domain/recipe.dart';
import 'package:kass_dalle/features/search/domain/explore_history.dart';
import 'package:kass_dalle/features/search/domain/search_models.dart';

GeneratedRecipeSuggestion _idea(String titre) => GeneratedRecipeSuggestion(
  recipe: Recipe(
    id: '',
    titre: titre,
    langue: 'fr',
    rawCooklang: 'Cuire @riz{200%g}.',
    imageUrls: const [],
    reviewStatus: ReviewStatus.draft,
    tags: const RecipeTags(themes: ['rapide'], prepTime: 10),
    ingredientsIndex: const ['riz'],
    createdBy: '',
    createdAt: DateTime(2026),
    updatedAt: DateTime(2026),
    portions: 4,
    ingredients: const [RecipeIngredient(name: 'riz', qty: '200', unit: 'g')],
  ),
  justification: 'Simple',
  variantLabel: 'Fidèle',
);

void main() {
  test('même requête, casse et accents ignorés : même identifiant', () {
    expect(
      ExploreHistoryEntry.idForQuery('  Poulet Curry '),
      ExploreHistoryEntry.idForQuery('poulet curry'),
    );
    expect(
      ExploreHistoryEntry.idForQuery('gâteau'),
      ExploreHistoryEntry.idForQuery('gateau'),
    );
    expect(
      ExploreHistoryEntry.idForQuery('poulet'),
      isNot(ExploreHistoryEntry.idForQuery('boeuf')),
    );
  });

  test('aller-retour d\'une entrée, brouillon enregistré compris', () {
    final created = DateTime(2026, 12, 1);
    final entry = ExploreHistoryEntry(
      id: 'abc',
      query: 'riz',
      createdAt: created,
      ideas: [_idea('A'), _idea('B'), _idea('C')],
      savedDraftIds: const {1: 'draft1'},
    );
    final back = ExploreHistoryEntry.fromMap('abc', entry.toMap(), created)!;
    expect(back.ideas.map((i) => i.recipe.titre), ['A', 'B', 'C']);
    expect(back.ideas.first.recipe.rawCooklang, 'Cuire @riz{200%g}.');
    expect(back.ideas.first.recipe.portions, 4);
    expect(back.ideas.first.recipe.tags.prepTime, 10);
    expect(back.ideas.first.recipe.ingredients.single.name, 'riz');
    expect(back.savedDraftIds, {1: 'draft1'});
    expect(back.allSaved, isFalse);
  });

  test('un document illisible est ignoré', () {
    expect(
      ExploreHistoryEntry.fromMap('x', {'query': 1}, DateTime(2026)),
      isNull,
    );
    expect(
      ExploreHistoryEntry.fromMap('x', {
        'query': 'a',
        'ideas': [],
      }, DateTime(2026)),
      isNull,
    );
  });

  test('une entrée expire après 3 jours', () {
    final entry = ExploreHistoryEntry(
      id: 'a',
      query: 'q',
      createdAt: DateTime(2026, 12, 1),
      ideas: [_idea('A')],
    );
    expect(entry.isExpiredAt(DateTime(2026, 12, 3, 23)), isFalse);
    expect(entry.isExpiredAt(DateTime(2026, 12, 4)), isTrue);
  });
}
