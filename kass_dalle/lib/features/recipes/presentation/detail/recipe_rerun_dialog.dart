import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../core/services/error_reporting.dart';
import '../../../../core/utils/context_extensions.dart';
import '../../../admin/data/ai_pricing.dart';
import '../../../admin/presentation/ai_pricing_section.dart';
import '../../../admin/presentation/billing_providers.dart';
import '../../../admin/presentation/costs_format.dart';
import '../../domain/recipe.dart';
import '../../domain/recipe_analysis.dart';
import '../recipe_analysis_providers.dart';

/// Coût estimé d'une relance, en dollars, ou `null` quand il ne peut pas être
/// annoncé : modèle inconnu (« Réglage du poste ») ou grille illisible.
///
/// Les prix viennent de la grille `app_config/ai_pricing`. Aucun prix de repli :
/// une grille illisible donne « inconnu », jamais un montant plausible.
double? estimateRerunCostUsd({
  required String? modelId,
  required int pages,
  required Map<String, AiModelPricing>? table,
}) {
  if (modelId == null || table == null || table.isEmpty) return null;
  final calls = AiPricing.costUsd(
    model: modelId,
    inputTokens: kRerunInputTokensPerPage * pages,
    outputTokens: kRerunOutputTokensPerPage * pages,
    table: table,
  );
  return calls;
}

/// Ouvre la boîte « Relancer l'analyse IA » et, sur confirmation, lance la relance.
Future<void> showRecipeRerunDialog(
  BuildContext context,
  WidgetRef ref,
  Recipe recipe,
) async {
  await showDialog<void>(
    context: context,
    builder: (_) => _RerunDialog(recipe: recipe, outerContext: context),
  );
}

class _RerunDialog extends ConsumerStatefulWidget {
  const _RerunDialog({required this.recipe, required this.outerContext});

  final Recipe recipe;
  final BuildContext outerContext;

  @override
  ConsumerState<_RerunDialog> createState() => _RerunDialogState();
}

class _RerunDialogState extends ConsumerState<_RerunDialog> {
  /// `null` : « Réglage du poste ».
  String? _model;
  bool _busy = false;
  Map<String, AiModelPricing>? _table;
  bool _tableLoaded = false;

  @override
  void initState() {
    super.initState();
    _loadPricing();
  }

  Future<void> _loadPricing() async {
    try {
      final table = await ref.read(aiPricingRepositoryProvider).load();
      if (mounted) setState(() => _table = table);
    } catch (error, stackTrace) {
      // La grille illisible n'est pas remplacée : le coût s'affiche « inconnu ».
      reportUnexpectedError(
        feature: 'recipes.analysis.pricing',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) setState(() => _table = null);
    } finally {
      if (mounted) setState(() => _tableLoaded = true);
    }
  }

  int get _pages => 1 + widget.recipe.additionalSourceFileUrls.length;

  String _costLabel() {
    if (_model == null) {
      return 'Coût estimé : selon le réglage du poste';
    }
    if (!_tableLoaded) return 'Coût estimé : calcul…';
    final usd = estimateRerunCostUsd(
      modelId: _model,
      pages: _pages,
      table: _table,
    );
    if (usd == null) return 'Coût estimé : inconnu';
    final rate = ref.watch(currencyRateProvider).value?.usdToEur ?? 0;
    return 'Coût estimé : environ ${formatMoney(usd, rate)}';
  }

  Future<void> _start() async {
    setState(() => _busy = true);
    final outer = widget.outerContext;
    final messenger = ScaffoldMessenger.of(outer);
    final router = GoRouter.of(outer);
    try {
      final result = await ref
          .read(recipeAnalysisRepositoryProvider)
          .start(recipeId: widget.recipe.id, model: _model);
      if (!mounted) return;
      Navigator.of(context).pop();
      final status = result['status'] as String?;
      if (status == 'queued') {
        messenger.showSnackBar(
          SnackBar(
            content: const Text(
              'Analyse lancée. Elle apparaît dans les brouillons.',
            ),
            action: SnackBarAction(
              label: 'Voir',
              onPressed: () => router.go('/drafts'),
            ),
          ),
        );
      } else {
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              (result['message'] as String?) ??
                  'La relance n\'a pas pu partir.',
            ),
          ),
        );
      }
    } catch (error) {
      if (!mounted) return;
      setState(() => _busy = false);
      context.showFailureSnackBar('Analyse non lancée', error);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Relancer l\'analyse IA'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Le scan original de « ${widget.recipe.titre} » est relu. La '
              'recette actuelle ne change pas : le résultat s\'ouvre dans '
              '« Nouvelles analyses », où vous comparez avant de remplacer.',
            ),
            const SizedBox(height: 16),
            const Text('Modèle'),
            RadioGroup<String?>(
              groupValue: _model,
              onChanged: (value) {
                if (_busy) return;
                setState(() => _model = value);
              },
              child: Column(
                children: [
                  const RadioListTile<String?>(
                    value: null,
                    dense: true,
                    title: Text('Réglage du poste'),
                    subtitle: Text(
                      'Le moteur choisi dans Admin › Moteur d\'IA.',
                    ),
                  ),
                  for (final m in kRerunModelChoices)
                    RadioListTile<String?>(
                      value: m.id,
                      dense: true,
                      title: Text(m.label),
                      subtitle: Text(m.hint),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Text('Pages lues : $_pages'),
            Text(_costLabel()),
            const SizedBox(height: 4),
            Text(
              'Limite : $kRerunDailyLimit relances par jour.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: const Text('Annuler'),
        ),
        FilledButton(
          onPressed: _busy ? null : _start,
          child: Text(_busy ? 'Lancement…' : 'Relancer'),
        ),
      ],
    );
  }
}
