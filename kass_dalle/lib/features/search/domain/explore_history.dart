import '../../recipes/domain/recipe.dart';
import '../../recipes/domain/recipe_filter.dart';
import 'search_models.dart';

/// Durée de conservation d'une entrée de l'historique de l'Explorer.
const Duration kExploreHistoryTtl = Duration(days: 3);

/// Nombre maximal d'entrées conservées par compte.
const int kExploreHistoryMaxEntries = 10;

/// Longueur maximale de la requête enregistrée (alignée sur la règle
/// Firestore `isExploreHistoryEntry`).
const int kExploreHistoryMaxQueryChars = 200;

/// Un lot de trois idées de l'IA, gardé pour le rouvrir sans nouvel appel.
///
/// Vit sous `users/{uid}/explore_history/{id}` : personnel, jamais dans un
/// document partagé.
class ExploreHistoryEntry {
  final String id;
  final String query;
  final DateTime createdAt;
  final List<GeneratedRecipeSuggestion> ideas;

  /// Identifiant du brouillon, par position de l'idée dans [ideas].
  final Map<int, String> savedDraftIds;

  const ExploreHistoryEntry({
    required this.id,
    required this.query,
    required this.createdAt,
    required this.ideas,
    this.savedDraftIds = const {},
  });

  /// Vrai si toutes les idées ont un brouillon.
  bool get allSaved =>
      ideas.isNotEmpty && ideas.indices.every(savedDraftIds.containsKey);

  bool isExpiredAt(DateTime now) =>
      now.difference(createdAt) >= kExploreHistoryTtl;

  /// Identifiant stable d'une requête : deux demandes au texte identique
  /// (casse et accents ignorés) partagent la même entrée.
  static String idForQuery(String query) {
    final folded = foldSearchText(query.trim());
    // FNV-1a 32 bits sur les unités UTF-16 : même résultat sur le web et sur
    // mobile, ce que `String.hashCode` ne garantit pas.
    var hash = 0x811c9dc5;
    for (final unit in folded.codeUnits) {
      hash = ((hash ^ unit) * 0x01000193) & 0xFFFFFFFF;
    }
    return hash.toRadixString(16).padLeft(8, '0');
  }

  Map<String, dynamic> toMap() => {
    'query': query.length > kExploreHistoryMaxQueryChars
        ? query.substring(0, kExploreHistoryMaxQueryChars)
        : query,
    'ideas': [for (final idea in ideas) ideaToMap(idea)],
    'saved': {for (final e in savedDraftIds.entries) '${e.key}': e.value},
  };

  /// Lit une entrée enregistrée. `null` quand le document est illisible :
  /// l'écran l'ignore au lieu de se fermer.
  static ExploreHistoryEntry? fromMap(
    String id,
    Map<String, dynamic> data,
    DateTime createdAt,
  ) {
    final query = data['query'];
    final rawIdeas = data['ideas'];
    if (query is! String || rawIdeas is! List) return null;
    final ideas = <GeneratedRecipeSuggestion>[];
    for (final raw in rawIdeas) {
      if (raw is! Map) return null;
      final idea = ideaFromMap(Map<String, dynamic>.from(raw), createdAt);
      if (idea == null) return null;
      ideas.add(idea);
    }
    if (ideas.isEmpty) return null;
    final saved = <int, String>{};
    final rawSaved = data['saved'];
    if (rawSaved is Map) {
      for (final e in rawSaved.entries) {
        final index = int.tryParse('${e.key}');
        final draft = e.value;
        if (index != null &&
            index >= 0 &&
            index < ideas.length &&
            draft is String &&
            draft.isNotEmpty) {
          saved[index] = draft;
        }
      }
    }
    return ExploreHistoryEntry(
      id: id,
      query: query,
      createdAt: createdAt,
      ideas: ideas,
      savedDraftIds: saved,
    );
  }

  static Map<String, dynamic> ideaToMap(GeneratedRecipeSuggestion idea) {
    final r = idea.recipe;
    final t = r.tags;
    return {
      'titre': r.titre,
      'langue': r.langue,
      'cooklang': r.rawCooklang,
      'portions': r.portions,
      'ingredients': [
        for (final i in r.ingredients)
          {'name': i.name, 'qty': i.qty, 'unit': i.unit},
      ],
      'ingredients_index': r.ingredientsIndex,
      'tags': {
        'themes': t.themes,
        'cuisines': t.cuisines,
        'occasions': t.occasions,
        'dish_types': t.dishTypes,
        'difficulty': t.difficulty,
        'prep_time': t.prepTime,
        'cook_time': t.cookTime,
      },
      'justification': idea.justification,
      'variant_label': idea.variantLabel,
    };
  }

  static GeneratedRecipeSuggestion? ideaFromMap(
    Map<String, dynamic> map,
    DateTime createdAt,
  ) {
    final titre = map['titre'];
    final cooklang = map['cooklang'];
    if (titre is! String || cooklang is! String) return null;
    List<String> strings(Object? raw) =>
        raw is List ? raw.whereType<String>().toList() : <String>[];
    final tags = map['tags'] is Map
        ? Map<String, dynamic>.from(map['tags'] as Map)
        : <String, dynamic>{};
    final ingredients = <RecipeIngredient>[
      if (map['ingredients'] is List)
        for (final raw in map['ingredients'] as List)
          if (raw is Map)
            RecipeIngredient(
              name: raw['name'] as String? ?? '',
              qty: raw['qty'] as String? ?? '',
              unit: raw['unit'] as String? ?? '',
            ),
    ];
    final recipe = Recipe(
      id: '',
      titre: titre,
      langue: map['langue'] as String? ?? 'fr',
      rawCooklang: cooklang,
      imageUrls: const [],
      reviewStatus: ReviewStatus.draft,
      tags: RecipeTags(
        themes: strings(tags['themes']),
        cuisines: strings(tags['cuisines']),
        occasions: strings(tags['occasions']),
        dishTypes: strings(tags['dish_types']),
        difficulty: tags['difficulty'] as String?,
        prepTime: (tags['prep_time'] as num?)?.toInt(),
        cookTime: (tags['cook_time'] as num?)?.toInt(),
      ),
      ingredientsIndex: strings(map['ingredients_index']),
      createdBy: '',
      createdAt: createdAt,
      updatedAt: createdAt,
      portions: (map['portions'] as num?)?.toInt(),
      ingredients: ingredients,
    );
    return GeneratedRecipeSuggestion(
      recipe: recipe,
      justification: map['justification'] as String? ?? '',
      variantLabel: map['variant_label'] as String? ?? '',
    );
  }
}

extension on List<Object?> {
  Iterable<int> get indices sync* {
    for (var i = 0; i < length; i++) {
      yield i;
    }
  }
}
