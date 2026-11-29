import 'package:cloud_firestore/cloud_firestore.dart';

import '../../../core/services/error_report_service.dart';
import '../../../core/services/gemini_service.dart';
import '../domain/recipe_analysis.dart';

/// Les nouvelles analyses d'une recette (`recipes/{id}/analyses/{runId}`).
///
/// Le serveur écrit ces documents ; le client les lit et déclenche les
/// callables. « Remplacer » et « Garder » passent par `applyRecipeRerunFn`, qui
/// vérifie les droits sur la recette.
class RecipeAnalysisRepository {
  final FirebaseFirestore _firestore;
  final GeminiService _gemini;
  final ErrorReportService _errorReportService;

  RecipeAnalysisRepository({
    required GeminiService gemini,
    FirebaseFirestore? firestore,
    ErrorReportService? errorReportService,
  }) : _gemini = gemini,
       _firestore = firestore ?? FirebaseFirestore.instance,
       _errorReportService =
           errorReportService ?? ErrorReportService(firestore: firestore);

  /// Les analyses lancées par [uid], la plus récente d'abord.
  Stream<List<RecipeAnalysis>> watchRequestedBy(String uid) {
    return _firestore
        .collectionGroup('analyses')
        .where('requested_by', isEqualTo: uid)
        .snapshots()
        .map((snapshot) {
          final list = snapshot.docs
              .map((d) => RecipeAnalysis.fromFirestore(d.id, d.data()))
              .toList();
          list.sort(
            (a, b) => (b.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0))
                .compareTo(
                  a.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0),
                ),
          );
          return list;
        });
  }

  /// Une analyse, en direct : la comparaison suit l'état « en cours ».
  Stream<RecipeAnalysis?> watch(String recipeId, String runId) {
    return _firestore
        .collection('recipes')
        .doc(recipeId)
        .collection('analyses')
        .doc(runId)
        .snapshots()
        .map((s) {
          final data = s.data();
          return data == null ? null : RecipeAnalysis.fromFirestore(s.id, data);
        });
  }

  /// Lance une relance. Rend la réponse du serveur : `status` vaut `queued`,
  /// `already_running`, `quota_exceeded` ou `scan_missing`, avec un `message`
  /// pour les trois derniers.
  Future<Map<String, dynamic>> start({
    required String recipeId,
    String? model,
  }) async {
    try {
      return await _gemini.startRecipeRerun(recipeId: recipeId, model: model);
    } catch (error, stackTrace) {
      await _errorReportService.reportError(
        feature: 'recipes.analysis.start',
        error: error,
        stackTrace: stackTrace,
        context: {'recipe_id': recipeId, 'model': model ?? 'poste'},
      );
      rethrow;
    }
  }

  /// « Remplacer » ([replace] vrai) ou « Garder l'actuelle » (faux).
  /// Rend le statut du serveur : `replaced`, `kept` ou `recipe_changed` (la
  /// recette a changé depuis le lancement : rappeler avec [acknowledgeChanges]).
  Future<String?> resolve({
    required String recipeId,
    required String runId,
    required bool replace,
    int? candidateIndex,
    bool acknowledgeChanges = false,
  }) async {
    try {
      return await _gemini.applyRecipeRerun(
        recipeId: recipeId,
        runId: runId,
        replace: replace,
        candidateIndex: candidateIndex,
        acknowledgeChanges: acknowledgeChanges,
      );
    } catch (error, stackTrace) {
      await _errorReportService.reportError(
        feature: 'recipes.analysis.resolve',
        error: error,
        stackTrace: stackTrace,
        context: {'recipe_id': recipeId, 'run_id': runId, 'replace': replace},
      );
      rethrow;
    }
  }
}
