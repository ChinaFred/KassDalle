import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../domain/recipe_analysis.dart';
import '../recipe_analysis_providers.dart';

/// La section « Nouvelles analyses » de « Brouillons & Traitements ».
///
/// Les relances d'analyse sont séparées des brouillons : elles ne sont ni des
/// recettes, ni validables, et ne se mêlent pas à la file. La section n'existe
/// que si elle contient une ligne. Repliable, avec son compteur.
class NewAnalysesSection extends ConsumerStatefulWidget {
  const NewAnalysesSection({super.key});

  @override
  ConsumerState<NewAnalysesSection> createState() => _NewAnalysesSectionState();
}

class _NewAnalysesSectionState extends ConsumerState<NewAnalysesSection> {
  bool _expanded = true;

  @override
  Widget build(BuildContext context) {
    final analyses = ref.watch(myRecipeAnalysesProvider).value ?? const [];
    if (analyses.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListTile(
          leading: const Icon(Icons.compare_arrows_outlined),
          title: Text('Nouvelles analyses (${analyses.length})'),
          trailing: Icon(_expanded ? Icons.expand_less : Icons.expand_more),
          onTap: () => setState(() => _expanded = !_expanded),
        ),
        if (_expanded)
          for (final analysis in analyses) _AnalysisTile(analysis: analysis),
        Divider(height: 1, color: theme.dividerColor),
      ],
    );
  }
}

class _AnalysisTile extends StatelessWidget {
  const _AnalysisTile({required this.analysis});

  final RecipeAnalysis analysis;

  @override
  Widget build(BuildContext context) {
    final (label, icon) = switch (analysis.status) {
      RecipeAnalysisStatus.running => ('En cours', Icons.hourglass_top),
      RecipeAnalysisStatus.error => ('Échec', Icons.error_outline),
      RecipeAnalysisStatus.done => (
        analysis.needsChoice ? 'À choisir' : 'Prête à comparer',
        Icons.check_circle_outline,
      ),
    };
    return ListTile(
      leading: Icon(icon),
      title: Text(
        analysis.recipeTitre.isEmpty ? 'Recette' : analysis.recipeTitre,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(
        analysis.status == RecipeAnalysisStatus.error &&
                (analysis.errorMessage ?? '').isNotEmpty
            ? '$label : ${analysis.errorMessage}'
            : '$label · ${analysis.pages} page${analysis.pages > 1 ? 's' : ''}',
      ),
      trailing: const Icon(Icons.chevron_right),
      onTap: () =>
          context.push('/drafts/analyses/${analysis.recipeId}/${analysis.id}'),
    );
  }
}
