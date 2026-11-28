import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kass_dalle/features/admin/data/ai_pricing.dart';
import 'package:kass_dalle/features/auth/domain/app_user.dart';
import 'package:kass_dalle/features/processing/domain/processing_job.dart';
import 'package:kass_dalle/features/recipes/domain/recipe.dart';
import 'package:kass_dalle/features/recipes/domain/recipe_analysis.dart';
import 'package:kass_dalle/features/recipes/presentation/detail/recipe_rerun_dialog.dart';

AppUser _user(UserRole role, {String uid = 'u1'}) => AppUser(
  uid: uid,
  email: 'u@example.test',
  displayName: 'Utilisateur',
  role: role,
  createdAt: DateTime(2026, 1, 1),
  lastSeenAt: DateTime(2026, 1, 1),
);

Recipe _recipe({
  String createdBy = 'u1',
  String? sourceFileUrl = 'scans/u1/page.jpg',
  RecipeOrigin? origin = RecipeOrigin.scan,
  String? sourceUrl,
}) => Recipe(
  id: 'r1',
  titre: 'Crêpes',
  langue: 'fr',
  rawCooklang: '',
  imageUrls: const [],
  reviewStatus: ReviewStatus.validated,
  tags: const RecipeTags(),
  ingredientsIndex: const [],
  createdBy: createdBy,
  createdAt: DateTime(2026, 9, 1),
  updatedAt: DateTime(2026, 9, 1),
  sourceFileUrl: sourceFileUrl,
  origin: origin,
  sourceUrl: sourceUrl,
);

void main() {
  group('canRerunAnalysis', () {
    test('éditeur sur sa recette scannée : oui', () {
      expect(canRerunAnalysis(_recipe(), _user(UserRole.editor)), isTrue);
    });
    test('administrateur sur la recette d\'un autre : oui', () {
      expect(
        canRerunAnalysis(_recipe(createdBy: 'autre'), _user(UserRole.admin)),
        isTrue,
      );
    });
    test('éditeur sur la recette d\'un autre : non', () {
      expect(
        canRerunAnalysis(_recipe(createdBy: 'autre'), _user(UserRole.editor)),
        isFalse,
      );
    });
    test('lecteur : non, même sur sa recette', () {
      expect(canRerunAnalysis(_recipe(), _user(UserRole.reader)), isFalse);
    });
    test('scan dissocié : non', () {
      expect(
        canRerunAnalysis(_recipe(sourceFileUrl: null), _user(UserRole.editor)),
        isFalse,
      );
    });
    test('import par lien : non', () {
      expect(
        canRerunAnalysis(
          _recipe(origin: RecipeOrigin.web),
          _user(UserRole.editor),
        ),
        isFalse,
      );
    });
    test('sans utilisateur : non', () {
      expect(canRerunAnalysis(_recipe(), null), isFalse);
    });
  });

  group('diffLines', () {
    test('lignes identiques', () {
      final d = diffLines(['a', 'b'], ['a', 'b']);
      expect(d.map((l) => l.mark), everyElement(DiffMark.same));
    });
    test('ligne ajoutée, retirée et conservée', () {
      final d = diffLines(
        ['200 g farine', '2 oeufs'],
        ['250 g farine', '2 oeufs'],
      );
      expect(d.map((l) => '${l.mark.name}:${l.text}').toList(), [
        'removed:200 g farine',
        'added:250 g farine',
        'same:2 oeufs',
      ]);
    });
    test('la casse et les espaces de bord sont ignorés', () {
      final d = diffLines(['Farine '], ['farine']);
      expect(d.single.mark, DiffMark.same);
    });
    test('listes vides', () {
      expect(diffLines([], []), isEmpty);
      expect(diffLines([], ['a']).single.mark, DiffMark.added);
      expect(diffLines(['a'], []).single.mark, DiffMark.removed);
    });
  });

  group('RecipeAnalysis.fromFirestore', () {
    test('une analyse terminée à une candidate désignée', () {
      final a = RecipeAnalysis.fromFirestore('run1', {
        'recipe_id': 'r1',
        'recipe_titre': 'Crêpes',
        'requested_by': 'u1',
        'status': 'done',
        'pages': 2,
        'chosen_index': 0,
        'created_at': Timestamp.fromDate(DateTime(2026, 11, 28)),
        'candidates': [
          {
            'titre': 'Crêpes',
            'raw_cooklang': 'x',
            'draft_cooklang': 'y',
            'portions': 4,
            'prep_time': 10,
            'ingredients': [
              {'name': 'farine', 'qty': '200', 'unit': 'g'},
            ],
            'fidelity_findings': [
              {'message': 'Un écart', 'items': []},
            ],
          },
        ],
      });
      expect(a.status, RecipeAnalysisStatus.done);
      expect(a.chosen?.titre, 'Crêpes');
      expect(a.chosen?.ingredients.single.line, '200 g farine');
      expect(a.chosen?.fidelityMessages, ['Un écart']);
      expect(a.needsChoice, isFalse);
      expect(a.pages, 2);
    });
    test('plusieurs candidates sans choix : l\'écran demande', () {
      final a = RecipeAnalysis.fromFirestore('run1', {
        'status': 'done',
        'chosen_index': null,
        'candidates': [
          {'titre': 'A'},
          {'titre': 'B'},
        ],
      });
      expect(a.needsChoice, isTrue);
      expect(a.chosen, isNull);
    });
    test('statut inconnu : en cours', () {
      expect(
        RecipeAnalysis.fromFirestore('r', {'status': 'zzz'}).status,
        RecipeAnalysisStatus.running,
      );
    });
  });

  group('estimateRerunCostUsd', () {
    const table = {
      'claude-opus-5': AiModelPricing(inputPerMillion: 5, outputPerMillion: 25),
    };
    test('modèle choisi et grille lisible : coût calculé de la grille', () {
      final usd = estimateRerunCostUsd(
        modelId: 'claude-opus-5',
        pages: 2,
        table: table,
      );
      expect(
        usd,
        closeTo(
          (kRerunInputTokensPerPage * 2 / 1e6) * 5 +
              (kRerunOutputTokensPerPage * 2 / 1e6) * 25,
          1e-9,
        ),
      );
    });
    test('« Réglage du poste » : coût inconnu', () {
      expect(
        estimateRerunCostUsd(modelId: null, pages: 1, table: table),
        isNull,
      );
    });
    test('grille illisible : coût inconnu, sans valeur de repli', () {
      expect(
        estimateRerunCostUsd(modelId: 'claude-opus-5', pages: 1, table: null),
        isNull,
      );
      expect(
        estimateRerunCostUsd(
          modelId: 'claude-opus-5',
          pages: 1,
          table: const {},
        ),
        isNull,
      );
    });
  });

  test('un job recipeRerun est lu comme tel, jamais comme un scan', () {
    final job = ProcessingJob.fromFirestore('j1', {
      'type': 'recipeRerun',
      'status': 'queued',
      'created_by': 'u1',
      'created_at': Timestamp.fromDate(DateTime(2026, 11, 28)),
      'updated_at': Timestamp.fromDate(DateTime(2026, 11, 28)),
    });
    expect(job.type, ProcessingJobType.recipeRerun);
  });
}
