import 'package:cloud_firestore/cloud_firestore.dart';

import '../../auth/domain/app_user.dart';
import 'recipe.dart';

/// Relance de l'analyse d'une recette depuis son scan original (ticket #243).
///
/// Le serveur écrit le résultat dans `recipes/{id}/analyses/{runId}` : une copie
/// attachée à la recette, que seul « Remplacer » applique. Le client lit ce
/// document et appelle `startRecipeRerunFn` / `applyRecipeRerunFn`.

/// Modèles proposés à la relance, en plus de « Réglage du poste ».
///
/// Liste de `ANTHROPIC_MODEL_CHOICES` (`callable/aiRoutingCallable.ts`). Le
/// serveur vérifie le modèle reçu contre sa propre liste : un identifiant
/// absent de celle-ci est refusé (`invalid-argument`).
const kRerunModelChoices = <RerunModel>[
  RerunModel(
    id: 'claude-opus-5',
    label: 'Opus 5',
    hint: 'Le plus soigneux, le plus cher.',
  ),
  RerunModel(
    id: 'claude-sonnet-5',
    label: 'Sonnet 5',
    hint: 'L\'équilibre par défaut.',
  ),
  RerunModel(
    id: 'claude-haiku-4-5',
    label: 'Haiku 4.5',
    hint: 'Le plus rapide, le moins cher.',
  ),
];

class RerunModel {
  final String id;
  final String label;
  final String hint;
  const RerunModel({required this.id, required this.label, required this.hint});
}

/// Relances par jour et par compte (`RERUN_DAILY_LIMIT`, `pipeline/recipeRerun.ts`).
const kRerunDailyLimit = 5;

/// Jetons moyens d'une relance, pour l'estimation du coût affichée avant l'appui.
///
/// Hypothèse à mesurer dans l'écran des dépenses d'IA après les premières
/// relances : une page lue et balisée coûte de l'ordre de 4 500 jetons en
/// entrée et 5 000 en sortie. Seuls les **prix** viennent de la grille
/// tarifaire ; ces volumes sont une estimation, présentée comme telle.
const kRerunInputTokensPerPage = 4500;
const kRerunOutputTokensPerPage = 5000;

/// La fiche propose-t-elle « Relancer l'analyse IA » ?
///
/// Il faut un scan encore rattaché (`source_file_url`) et une origine `scan`
/// (déduite pour les documents d'avant le champ). Le rôle : éditeur ou
/// administrateur, sur une recette qu'il peut modifier (créateur ou
/// administrateur). Le lecteur ne la voit pas. Même règle côté serveur :
/// `rerunDenial` (`pipeline/recipeRerun.ts`).
bool canRerunAnalysis(Recipe recipe, AppUser? user) {
  if (user == null || !user.canEdit) return false;
  if (!user.canModifyRecipe(recipe.createdBy)) return false;
  final file = recipe.sourceFileUrl;
  if (file == null || file.isEmpty) return false;
  return recipe.effectiveOrigin == RecipeOrigin.scan;
}

enum RecipeAnalysisStatus { running, done, error }

/// Une recette lue par la relance, telle que le serveur l'a écrite.
class AnalysisCandidate {
  final String titre;
  final String rawCooklang;
  final String draftCooklang;
  final int? portions;
  final int? prepTime;
  final int? cookTime;
  final int? restTime;
  final List<AnalysisIngredient> ingredients;
  final String? fidelityLevel;
  final List<String> fidelityMessages;
  final String? langueOrigine;

  const AnalysisCandidate({
    required this.titre,
    required this.rawCooklang,
    required this.draftCooklang,
    this.portions,
    this.prepTime,
    this.cookTime,
    this.restTime,
    this.ingredients = const [],
    this.fidelityLevel,
    this.fidelityMessages = const [],
    this.langueOrigine,
  });

  factory AnalysisCandidate.fromMap(Map<String, dynamic> data) {
    int? asInt(Object? v) => v is num ? v.toInt() : null;
    return AnalysisCandidate(
      titre: data['titre'] as String? ?? '',
      rawCooklang: data['raw_cooklang'] as String? ?? '',
      draftCooklang: data['draft_cooklang'] as String? ?? '',
      portions: asInt(data['portions']),
      prepTime: asInt(data['prep_time']),
      cookTime: asInt(data['cook_time']),
      restTime: asInt(data['rest_time']),
      ingredients: [
        for (final i in (data['ingredients'] as List? ?? const []))
          if (i is Map)
            AnalysisIngredient.fromMap(Map<String, dynamic>.from(i)),
      ],
      fidelityLevel: data['fidelity_level'] as String?,
      fidelityMessages: [
        for (final f in (data['fidelity_findings'] as List? ?? const []))
          if (f is Map && f['message'] is String) f['message'] as String,
      ],
      langueOrigine: data['langue_origine'] as String?,
    );
  }
}

class AnalysisIngredient {
  final String name;
  final String qty;
  final String unit;
  final String? note;

  const AnalysisIngredient({
    required this.name,
    this.qty = '',
    this.unit = '',
    this.note,
  });

  factory AnalysisIngredient.fromMap(Map<String, dynamic> data) =>
      AnalysisIngredient(
        name: data['name'] as String? ?? '',
        qty: '${data['qty'] ?? ''}',
        unit: '${data['unit'] ?? ''}',
        note: data['note'] as String?,
      );

  /// La ligne comme l'écran de comparaison l'affiche : « 200 g farine ».
  String get line =>
      [qty, unit, name].where((s) => s.trim().isNotEmpty).join(' ');
}

/// Un document `recipes/{id}/analyses/{runId}`.
class RecipeAnalysis {
  final String id;
  final String recipeId;
  final String recipeTitre;
  final String requestedBy;
  final RecipeAnalysisStatus status;
  final String? model;
  final int pages;
  final int? chosenIndex;
  final List<AnalysisCandidate> candidates;
  final String? errorMessage;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  /// `updated_at` de la recette au lancement : un écart signale une édition
  /// faite pendant l'analyse.
  final DateTime? recipeUpdatedAt;

  const RecipeAnalysis({
    required this.id,
    required this.recipeId,
    required this.recipeTitre,
    required this.requestedBy,
    required this.status,
    this.model,
    this.pages = 1,
    this.chosenIndex,
    this.candidates = const [],
    this.errorMessage,
    this.createdAt,
    this.updatedAt,
    this.recipeUpdatedAt,
  });

  /// Plusieurs candidates sans choix du serveur : l'écran demande laquelle comparer.
  bool get needsChoice =>
      status == RecipeAnalysisStatus.done &&
      chosenIndex == null &&
      candidates.length > 1;

  AnalysisCandidate? get chosen {
    final i = chosenIndex;
    if (i == null || i < 0 || i >= candidates.length) return null;
    return candidates[i];
  }

  static DateTime? _date(Object? v) => v is Timestamp ? v.toDate() : null;

  factory RecipeAnalysis.fromFirestore(String id, Map<String, dynamic> data) {
    return RecipeAnalysis(
      id: id,
      recipeId: data['recipe_id'] as String? ?? '',
      recipeTitre: data['recipe_titre'] as String? ?? '',
      requestedBy: data['requested_by'] as String? ?? '',
      status: RecipeAnalysisStatus.values.firstWhere(
        (s) => s.name == data['status'],
        orElse: () => RecipeAnalysisStatus.running,
      ),
      model: data['model'] as String?,
      pages: (data['pages'] as num?)?.toInt() ?? 1,
      chosenIndex: (data['chosen_index'] as num?)?.toInt(),
      candidates: [
        for (final c in (data['candidates'] as List? ?? const []))
          if (c is Map) AnalysisCandidate.fromMap(Map<String, dynamic>.from(c)),
      ],
      errorMessage: data['error_message'] as String?,
      createdAt: _date(data['created_at']),
      updatedAt: _date(data['updated_at']),
      recipeUpdatedAt: _date(data['recipe_updated_at']),
    );
  }
}

/// Une ligne de la comparaison : texte et statut face à l'autre version.
enum DiffMark { same, added, removed }

class DiffLine {
  final String text;
  final DiffMark mark;
  const DiffLine(this.text, this.mark);
}

/// Différences entre deux listes de lignes (ingrédients, étapes).
///
/// Plus longue sous-suite commune : une ligne présente des deux côtés est
/// `same`, une ligne de l'actuelle absente de la nouvelle est `removed`, une
/// ligne de la nouvelle absente de l'actuelle est `added`. Pure, testée.
List<DiffLine> diffLines(List<String> before, List<String> after) {
  String norm(String s) => s.trim().toLowerCase();
  final n = before.length;
  final m = after.length;
  final lcs = List.generate(n + 1, (_) => List.filled(m + 1, 0));
  for (var i = n - 1; i >= 0; i--) {
    for (var j = m - 1; j >= 0; j--) {
      lcs[i][j] = norm(before[i]) == norm(after[j])
          ? lcs[i + 1][j + 1] + 1
          : (lcs[i + 1][j] >= lcs[i][j + 1] ? lcs[i + 1][j] : lcs[i][j + 1]);
    }
  }
  final out = <DiffLine>[];
  var i = 0;
  var j = 0;
  while (i < n && j < m) {
    if (norm(before[i]) == norm(after[j])) {
      out.add(DiffLine(after[j], DiffMark.same));
      i++;
      j++;
    } else if (lcs[i + 1][j] >= lcs[i][j + 1]) {
      out.add(DiffLine(before[i++], DiffMark.removed));
    } else {
      out.add(DiffLine(after[j++], DiffMark.added));
    }
  }
  while (i < n) {
    out.add(DiffLine(before[i++], DiffMark.removed));
  }
  while (j < m) {
    out.add(DiffLine(after[j++], DiffMark.added));
  }
  return out;
}
