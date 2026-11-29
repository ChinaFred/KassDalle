import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../core/utils/context_extensions.dart';
import '../../../../core/utils/platform_utils.dart';
import '../../../../core/widgets/app_states.dart';
import '../../domain/recipe.dart';
import '../../domain/recipe_analysis.dart';
import '../recipe_analysis_providers.dart';
import '../recipe_providers.dart';

/// Écran de comparaison : la recette actuelle et la nouvelle lecture du scan.
///
/// Deux choix : « Remplacer par la nouvelle analyse » (après confirmation) et
/// « Garder la recette actuelle ». Rien n'est écrit dans la recette avant
/// « Remplacer ». Côte à côte sur grand écran, deux onglets sur téléphone.
class AnalysisCompareScreen extends ConsumerStatefulWidget {
  const AnalysisCompareScreen({
    super.key,
    required this.recipeId,
    required this.runId,
  });

  final String recipeId;
  final String runId;

  @override
  ConsumerState<AnalysisCompareScreen> createState() =>
      _AnalysisCompareScreenState();
}

class _AnalysisCompareScreenState extends ConsumerState<AnalysisCompareScreen> {
  bool _busy = false;
  bool _showDiff = true;

  /// Candidate choisie à la main quand le serveur n'en a pas désigné.
  int? _picked;

  Future<void> _resolve({
    required bool replace,
    required RecipeAnalysis analysis,
  }) async {
    if (replace) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Remplacer la recette ?'),
          content: const Text(
            'Le texte, les ingrédients, les temps et les parts de la recette '
            'sont remplacés par la nouvelle analyse. Les modifications faites '
            'à la main sur ces champs sont effacées, et la version actuelle '
            'n\'est pas conservée. Annotations, notes, livre et photos ne '
            'changent pas.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Annuler'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Remplacer'),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.of(context);
    final scheme = Theme.of(context).colorScheme;
    final router = GoRouter.of(context);
    try {
      final repo = ref.read(recipeAnalysisRepositoryProvider);
      var status = await repo.resolve(
        recipeId: widget.recipeId,
        runId: widget.runId,
        replace: replace,
        candidateIndex: _picked,
      );
      if (status == 'recipe_changed') {
        if (!mounted) return;
        final again = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('La recette a changé'),
            content: const Text(
              'La recette a été modifiée depuis le lancement de l\'analyse. '
              'Remplacer efface ces modifications.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Annuler'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Remplacer quand même'),
              ),
            ],
          ),
        );
        if (again != true) {
          if (mounted) setState(() => _busy = false);
          return;
        }
        status = await repo.resolve(
          recipeId: widget.recipeId,
          runId: widget.runId,
          replace: true,
          candidateIndex: _picked,
          acknowledgeChanges: true,
        );
      }
      messenger.showSuccessMessage(
        replace ? 'Recette remplacée.' : 'Recette actuelle conservée.',
        scheme: scheme,
      );
      if (replace) {
        router.go('/recipes/${widget.recipeId}');
      } else if (router.canPop()) {
        router.pop();
      } else {
        router.go('/drafts');
      }
    } catch (error) {
      if (!mounted) return;
      setState(() => _busy = false);
      context.showFailureSnackBar(
        replace ? 'Recette non remplacée' : 'Analyse non supprimée',
        error,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final key = (recipeId: widget.recipeId, runId: widget.runId);
    final analysisAsync = ref.watch(recipeAnalysisProvider(key));
    final recipe = ref.watch(recipeDetailProvider(widget.recipeId)).value;
    return Scaffold(
      appBar: AppBar(title: const Text('Nouvelle analyse')),
      body: analysisAsync.when(
        loading: () => const AppLoadingState(),
        error: (e, _) => AppErrorState(
          error: e,
          onRetry: () => ref.invalidate(recipeAnalysisProvider(key)),
        ),
        data: (analysis) {
          if (analysis == null) {
            return const AppEmptyState(
              icon: Icons.inbox_outlined,
              title: 'Analyse introuvable',
              message: 'Elle a été remplacée, supprimée ou tranchée.',
            );
          }
          return _body(context, analysis, recipe);
        },
      ),
    );
  }

  Widget _body(BuildContext context, RecipeAnalysis analysis, Recipe? recipe) {
    switch (analysis.status) {
      case RecipeAnalysisStatus.running:
        return const AppLoadingState(label: 'Relecture du scan en cours…');
      case RecipeAnalysisStatus.error:
        return AppEmptyState(
          icon: Icons.error_outline,
          title: 'Échec de l\'analyse',
          message: analysis.errorMessage ?? 'L\'analyse a échoué.',
          action: FilledButton(
            onPressed: _busy
                ? null
                : () => _resolve(replace: false, analysis: analysis),
            child: const Text('Supprimer'),
          ),
        );
      case RecipeAnalysisStatus.done:
        break;
    }
    final index = analysis.chosenIndex ?? _picked;
    if (index == null || index >= analysis.candidates.length) {
      return _CandidatePicker(
        analysis: analysis,
        onPick: (i) => setState(() => _picked = i),
      );
    }
    final next = analysis.candidates[index];
    if (recipe == null) return const AppLoadingState();
    final moved =
        analysis.recipeUpdatedAt != null &&
        recipe.updatedAt.isAfter(
          analysis.recipeUpdatedAt!.add(const Duration(seconds: 1)),
        );
    final view = _CompareView.build(
      recipe,
      next,
      analysis,
      showDiff: _showDiff,
    );
    final wide =
        MediaQuery.sizeOf(context).width >= PlatformUtils.wideBreakpoint;
    final bar = SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            Expanded(
              child: OutlinedButton(
                onPressed: _busy
                    ? null
                    : () => _resolve(replace: false, analysis: analysis),
                child: const Text('Garder l\'actuelle'),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: FilledButton(
                onPressed: _busy
                    ? null
                    : () => _resolve(replace: true, analysis: analysis),
                child: Text(
                  wide ? 'Remplacer par la nouvelle analyse' : 'Remplacer',
                ),
              ),
            ),
          ],
        ),
      ),
    );

    return Column(
      children: [
        if (moved)
          const MaterialBanner(
            content: Text(
              'La recette a changé depuis le lancement de l\'analyse. '
              'Remplacer efface ces modifications.',
            ),
            actions: [SizedBox.shrink()],
          ),
        SwitchListTile(
          dense: true,
          title: const Text('Voir les différences'),
          value: _showDiff,
          onChanged: (v) => setState(() => _showDiff = v),
        ),
        Expanded(
          child: wide
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: _Column(title: 'Actuelle', lines: view.before),
                    ),
                    const VerticalDivider(width: 1),
                    Expanded(
                      child: _Column(title: 'Nouvelle', lines: view.after),
                    ),
                  ],
                )
              : DefaultTabController(
                  length: 2,
                  child: Column(
                    children: [
                      const TabBar(
                        tabs: [
                          Tab(text: 'Actuelle'),
                          Tab(text: 'Nouvelle'),
                        ],
                      ),
                      Expanded(
                        child: TabBarView(
                          children: [
                            _Column(title: null, lines: view.before),
                            _Column(title: null, lines: view.after),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
        ),
        bar,
      ],
    );
  }
}

class _CandidatePicker extends StatelessWidget {
  const _CandidatePicker({required this.analysis, required this.onPick});

  final RecipeAnalysis analysis;
  final void Function(int index) onPick;

  @override
  Widget build(BuildContext context) {
    return ListView(
      children: [
        const Padding(
          padding: EdgeInsets.all(16),
          child: Text(
            'La page contient plusieurs recettes. Choisissez celle à comparer '
            'avec « la recette actuelle ».',
          ),
        ),
        for (final (i, c) in analysis.candidates.indexed)
          ListTile(
            leading: const Icon(Icons.restaurant_menu_outlined),
            title: Text(c.titre.isEmpty ? 'Recette ${i + 1}' : c.titre),
            onTap: () => onPick(i),
          ),
      ],
    );
  }
}

/// Une ligne de la comparaison, marquée si elle est ajoutée ou retirée.
class _Line {
  final String text;
  final DiffMark mark;
  final bool heading;
  const _Line(this.text, {this.mark = DiffMark.same, this.heading = false});
}

class _CompareView {
  final List<_Line> before;
  final List<_Line> after;
  const _CompareView(this.before, this.after);

  static List<String> _steps(String cooklang) => cooklang
      .split('\n')
      .map((l) => l.trim())
      .where((l) => l.isNotEmpty && !l.startsWith('>>'))
      .toList();

  static String _time(int? v) => v == null ? '—' : '$v min';

  factory _CompareView.build(
    Recipe current,
    AnalysisCandidate next,
    RecipeAnalysis analysis, {
    required bool showDiff,
  }) {
    final before = <_Line>[];
    final after = <_Line>[];

    void single(String heading, String a, String b) {
      final changed = showDiff && a != b;
      before.add(_Line(heading, heading: true));
      after.add(_Line(heading, heading: true));
      before.add(_Line(a, mark: changed ? DiffMark.removed : DiffMark.same));
      after.add(_Line(b, mark: changed ? DiffMark.added : DiffMark.same));
    }

    void lists(String heading, List<String> a, List<String> b) {
      before.add(_Line(heading, heading: true));
      after.add(_Line(heading, heading: true));
      if (!showDiff) {
        before.addAll(a.map((t) => _Line(t)));
        after.addAll(b.map((t) => _Line(t)));
        return;
      }
      for (final d in diffLines(a, b)) {
        switch (d.mark) {
          case DiffMark.same:
            before.add(_Line(d.text));
            after.add(_Line(d.text));
          case DiffMark.removed:
            before.add(_Line(d.text, mark: DiffMark.removed));
          case DiffMark.added:
            after.add(_Line(d.text, mark: DiffMark.added));
        }
      }
    }

    single('Titre', current.titre, next.titre);
    single(
      'Parts',
      current.portions?.toString() ?? '—',
      next.portions?.toString() ?? '—',
    );
    single(
      'Temps',
      'Préparation ${_time(current.tags.prepTime)} · cuisson ${_time(current.tags.cookTime)}',
      'Préparation ${_time(next.prepTime)} · cuisson ${_time(next.cookTime)}',
    );
    lists(
      'Ingrédients',
      [
        for (final i in current.ingredients)
          [i.qty, i.unit, i.name].where((s) => s.trim().isNotEmpty).join(' '),
      ],
      [for (final i in next.ingredients) i.line],
    );
    lists(
      'Étapes',
      _steps(current.draftCooklang ?? current.rawCooklang),
      _steps(next.draftCooklang),
    );
    before.add(const _Line('Alertes de fidélité', heading: true));
    after.add(const _Line('Alertes de fidélité', heading: true));
    before.addAll(
      current.fidelityFindings.isEmpty
          ? [const _Line('Aucune')]
          : current.fidelityFindings.map((f) => _Line(f.message)),
    );
    after.addAll(
      next.fidelityMessages.isEmpty
          ? [const _Line('Aucune')]
          : next.fidelityMessages.map((m) => _Line(m)),
    );
    return _CompareView(before, after);
  }
}

class _Column extends StatelessWidget {
  const _Column({required this.title, required this.lines});

  final String? title;
  final List<_Line> lines;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        if (title != null) Text(title!, style: theme.textTheme.titleMedium),
        for (final l in lines)
          if (l.heading)
            Padding(
              padding: const EdgeInsets.only(top: 12, bottom: 4),
              child: Text(l.text, style: theme.textTheme.titleSmall),
            )
          else
            Container(
              margin: const EdgeInsets.symmetric(vertical: 1),
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              color: switch (l.mark) {
                DiffMark.added => theme.colorScheme.primaryContainer,
                DiffMark.removed => theme.colorScheme.errorContainer,
                DiffMark.same => null,
              },
              child: Text(switch (l.mark) {
                DiffMark.added => '+ ${l.text}',
                DiffMark.removed => '− ${l.text}',
                DiffMark.same => l.text,
              }),
            ),
      ],
    );
  }
}
