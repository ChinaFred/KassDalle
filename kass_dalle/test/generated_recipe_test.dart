import 'package:flutter_test/flutter_test.dart';
import 'package:kass_dalle/features/search/domain/generated_recipe.dart';

void main() {
  group('recipeFromGeneratedRaw', () {
    test('garde la note de préparation renvoyée par le modèle (#253)', () {
      final recipe = recipeFromGeneratedRaw({
        'titre': 'Soupe',
        'cooklang': 'Faire suer @oignons{2} hachés.',
        'ingredients': [
          {'name': 'oignons', 'qty': '2', 'unit': '', 'note': ' hachés '},
          {'name': 'sel', 'qty': '', 'unit': '', 'note': ''},
          {'name': 'poivre', 'qty': '', 'unit': ''},
        ],
      }, fallbackTitle: 'Recette');

      expect(recipe.ingredients.map((i) => i.name), [
        'oignons',
        'sel',
        'poivre',
      ]);
      expect(recipe.ingredients[0].note, 'hachés');
      expect(recipe.ingredients[1].note, isNull);
      expect(recipe.ingredients[2].note, isNull);
    });
  });
}
