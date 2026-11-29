import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/services/gemini_providers.dart';
import '../../auth/presentation/auth_providers.dart';
import '../data/recipe_analysis_repository.dart';
import '../domain/recipe_analysis.dart';

final recipeAnalysisRepositoryProvider = Provider<RecipeAnalysisRepository>((
  ref,
) {
  return RecipeAnalysisRepository(gemini: ref.watch(geminiServiceProvider));
});

/// Les relances d'analyse lancées par le compte connecté — la section
/// « Nouvelles analyses » de « Brouillons & Traitements ».
final myRecipeAnalysesProvider = StreamProvider<List<RecipeAnalysis>>((ref) {
  final uid = ref.watch(appUserProvider).value?.uid;
  if (uid == null) return const Stream.empty();
  return ref.watch(recipeAnalysisRepositoryProvider).watchRequestedBy(uid);
});

/// Une analyse précise, suivie en direct.
final recipeAnalysisProvider =
    StreamProvider.family<RecipeAnalysis?, ({String recipeId, String runId})>((
      ref,
      key,
    ) {
      return ref
          .watch(recipeAnalysisRepositoryProvider)
          .watch(key.recipeId, key.runId);
    });
