import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kass_dalle/features/auth/presentation/auth_providers.dart';
import 'package:kass_dalle/features/recipes/domain/recipe.dart';
import 'package:kass_dalle/features/recipes/presentation/cooklang_preview.dart';
import 'package:kass_dalle/features/search/presentation/generated_recipe_screen.dart';

// Ticket #257 : l'onglet « CookLang » d'une idée générée s'ouvre sur l'aperçu
// mis en forme, pas sur le texte brut.

Recipe _recipe() => Recipe(
  id: '',
  titre: 'Tarte aux poireaux',
  langue: 'fr',
  rawCooklang: 'Émincez les @poireaux{3}.',
  imageUrls: const [],
  reviewStatus: ReviewStatus.draft,
  tags: const RecipeTags(),
  ingredientsIndex: const [],
  createdBy: 'uid',
  createdAt: DateTime(2026, 11, 29),
  updatedAt: DateTime(2026, 11, 29),
);

Future<void> _pump(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [canEditProvider.overrideWithValue(true)],
      child: MaterialApp(
        home: GeneratedRecipeScreen(
          recipe: _recipe(),
          onSave: (_) async => 'id',
        ),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  testWidgets('disposition large : le CookLang s\'ouvre sur l\'aperçu', (
    tester,
  ) async {
    await _pump(tester, const Size(1600, 1000));
    expect(find.byType(CooklangPreview), findsOneWidget);
  });

  testWidgets(
    'disposition étroite : l\'onglet CookLang s\'ouvre sur l\'aperçu',
    (tester) async {
      await _pump(tester, const Size(400, 900));
      expect(find.byType(CooklangPreview), findsNothing);
      await tester.tap(find.widgetWithText(Tab, 'CookLang'));
      await tester.pumpAndSettle();
      expect(find.byType(CooklangPreview), findsOneWidget);
    },
  );
}
