/**
 * Relance de l'analyse d'une recette depuis son scan original.
 *
 * Le job `recipeRerun` rejoue la lecture de la page (poste
 * `rerun_transcription_page`), la traduction au besoin (`recipe_translation`),
 * le balisage (`rerun_recipe_tagging`) et le contrôle de fidélité. Il ne fait
 * ni illustrations, ni détection de doublons, ni rangement dans un livre, et
 * **n'écrit jamais dans `recipes/{id}`** : le résultat va dans
 * `recipes/{id}/analyses/{runId}`, une copie attachée que seul « Remplacer »
 * (`applyRecipeRerunFn`) applique à la recette.
 *
 * L'orchestration (`runRerunAnalysis`) reçoit ses dépendances : le seul
 * écrivain qu'elle connaît est `writeAnalysis`, ce qui rend l'absence
 * d'écriture sur la recette vérifiable par un test.
 */

import {
  stripMeta,
  extractTitle,
  extractPortions,
  extractTags,
  buildIngredientsIndex,
} from "../cooklang/parser";
import type { PageTranscription, TranscribedRecipe } from "../gemini/transcription";
import type { TaggedRecipe } from "../gemini/tagging";
import type { FidelityReport } from "../gemini/fidelity";
import { originalTextDocument } from "./originalText";
import { titleKey } from "./duplicateDetection";
import { ingredientsFromCooklang } from "./ingredientsFromCooklang";

/** Type du job créé par `startRecipeRerunFn`. */
export const RERUN_JOB_TYPE = "recipeRerun";

/** Sous-collection de `recipes/{id}` qui porte les nouvelles analyses. */
export const SUBCOLL_ANALYSES = "analyses";

/** Relances par jour et par compte, en plus du plafond du jour de `withDailyBudget`. */
export const RERUN_DAILY_LIMIT = 5;

/** Une analyse « en cours » plus vieille que cela est tenue pour abandonnée. */
export const RERUN_STALE_MS = 30 * 60 * 1000;

/** Candidates gardées quand le titre ne désigne pas une recette de la page. */
export const MAX_CANDIDATES = 5;

export type AnalysisStatus = "running" | "done" | "error";

/** Ingrédient tel que `recipes/{id}.ingredients` le stocke. */
export interface AnalysisIngredient {
  name: string;
  qty: string;
  unit: string;
  note?: string;
  category?: string;
  source?: string;
}

/** Une recette lue par la relance, prête à remplacer l'actuelle. */
export interface AnalysisCandidate {
  titre: string;
  raw_cooklang: string;
  draft_cooklang: string;
  portions: number | null;
  prep_time: number | null;
  cook_time: number | null;
  rest_time: number | null;
  ingredients: AnalysisIngredient[];
  ingredients_index: string[];
  fidelity_level: string | null;
  fidelity_findings: Array<{ message: string; items: string[] }>;
  /** Texte d'origine d'une recette traduite, sans date ; `null` si écrite en français. */
  origine: Record<string, unknown> | null;
  langue_origine: string | null;
}

/** Ce que `writeAnalysis` reçoit : les champs qui changent, jamais la recette. */
export interface AnalysisResult {
  status: AnalysisStatus;
  candidates: AnalysisCandidate[];
  /** Rang de la candidate à comparer ; `null` quand l'écran doit demander laquelle. */
  chosen_index: number | null;
  pages: number;
  error_message?: string | null;
}

/**
 * Rang de la candidate qui est la recette relancée.
 *
 * - une seule candidate sur la page : c'est elle, quel que soit son titre
 *   (une meilleure lecture peut corriger le titre) ;
 * - sinon, la seule dont la clé de titre égale celle de la recette ;
 * - sinon `null` : zéro ou plusieurs correspondances, l'écran demande.
 */
export function chooseCandidateIndex(
  titles: readonly string[],
  recipeTitle: string | null | undefined,
): number | null {
  if (titles.length === 1) return 0;
  const key = titleKey(recipeTitle);
  if (!key) return null;
  const hits = titles.map((t, i) => (titleKey(t) === key ? i : -1)).filter((i) => i >= 0);
  return hits.length === 1 ? hits[0] : null;
}

/**
 * Rangs des recettes de la page à baliser : la désignée seule quand le titre la
 * trouve, sinon toutes, jusqu'à `MAX_CANDIDATES`.
 */
export function indicesToTag(titles: readonly string[], chosen: number | null): number[] {
  if (chosen != null) return [chosen];
  return titles.map((_, i) => i).slice(0, MAX_CANDIDATES);
}

/** Liste stockée d'une recette, comme `saveDraft` l'écrit (sans normalisation des référentiels). */
export function storedIngredientsFrom(
  tagged: TaggedRecipe,
  cooklang: string,
): AnalysisIngredient[] {
  const fromTagging: AnalysisIngredient[] = tagged.ingredients.map((i) => ({
    name: i.nom,
    qty: i.qte,
    unit: i.unite,
    ...(i.note ? { note: i.note } : {}),
    ...(i.section ? { category: i.section } : {}),
    ...(i.brut ? { source: i.brut } : {}),
  }));
  if (fromTagging.length > 0) return fromTagging;
  // Une recette en prose n'a pas de liste à normaliser : on la dérive du texte balisé.
  return ingredientsFromCooklang(cooklang).map((i) => ({
    name: i.name,
    qty: i.qty,
    unit: i.unit,
    ...(i.note ? { note: i.note } : {}),
    ...(i.category ? { category: i.category } : {}),
  }));
}

/** Candidate écrite dans l'analyse, à partir d'une recette balisée et contrôlée. */
export function buildCandidate(args: {
  recette: TranscribedRecipe;
  tagged: TaggedRecipe;
  fidelity: FidelityReport;
  cooklang: string;
}): AnalysisCandidate {
  const { recette, tagged, fidelity, cooklang } = args;
  const tags = extractTags(cooklang);
  const ingredients = storedIngredientsFrom(tagged, cooklang);
  return {
    titre: extractTitle(cooklang) || recette.titre,
    raw_cooklang: cooklang,
    draft_cooklang: stripMeta(cooklang) || cooklang,
    portions: extractPortions(cooklang) ?? null,
    prep_time: tags.prepTime ?? null,
    cook_time: tags.cookTime ?? null,
    rest_time: tags.restTime ?? null,
    ingredients,
    ingredients_index: buildIngredientsIndex(
      ingredients.map((i) => ({ name: i.name, qty: i.qty, unit: i.unit })),
    ),
    fidelity_level: fidelity.level !== "ok" ? fidelity.level : null,
    fidelity_findings:
      fidelity.level !== "ok"
        ? fidelity.findings.map((f) => ({ message: f.message, items: f.items ?? [] }))
        : [],
    origine: recette.traduction ? originalTextDocument(recette.traduction, null) : null,
    langue_origine: recette.traduction?.langue ?? null,
  };
}

/** Dépendances de `runRerunAnalysis` : les appels d'IA et l'unique écriture. */
export interface RerunDeps {
  transcribe: () => Promise<PageTranscription>;
  needsTranslation: (r: TranscribedRecipe) => boolean;
  translate: (r: TranscribedRecipe) => Promise<TranscribedRecipe>;
  tag: (r: TranscribedRecipe) => Promise<TaggedRecipe>;
  checkFidelity: (r: TranscribedRecipe, t: TaggedRecipe) => FidelityReport;
  verbatim: (r: TranscribedRecipe) => string;
  /** Seule écriture de la relance : le document `analyses/{runId}`. */
  writeAnalysis: (result: AnalysisResult) => Promise<void>;
}

/** La page relue ne contient aucune recette : rien à comparer. */
export class RerunNothingFound extends Error {
  constructor() {
    super("Aucune recette lisible sur le scan original.");
    this.name = "RerunNothingFound";
  }
}

/**
 * Rejoue lecture, traduction, balisage et fidélité, puis écrit l'analyse.
 * Ne lit ni n'écrit la recette : `recipeTitle` suffit à désigner la candidate.
 */
export async function runRerunAnalysis(args: {
  recipeTitle: string;
  pages: number;
  deps: RerunDeps;
}): Promise<AnalysisResult> {
  const { deps } = args;
  const transcription = await deps.transcribe();
  if (transcription.pageType !== "recipe" || transcription.recettes.length === 0) {
    throw new RerunNothingFound();
  }

  const chosen = chooseCandidateIndex(
    transcription.recettes.map((r) => r.titre),
    args.recipeTitle,
  );
  const candidates: AnalysisCandidate[] = [];
  for (const index of indicesToTag(
    transcription.recettes.map((r) => r.titre),
    chosen,
  )) {
    let recette = transcription.recettes[index];
    if (deps.needsTranslation(recette)) recette = await deps.translate(recette);
    const tagged = await deps.tag(recette);
    const fidelity = deps.checkFidelity(recette, tagged);
    // Mieux vaut une recette exacte et non balisée qu'une recette balisée et fausse.
    const cooklang = fidelity.rejette ? deps.verbatim(recette) : tagged.cooklang;
    candidates.push(buildCandidate({ recette, tagged, fidelity, cooklang }));
  }

  const result: AnalysisResult = {
    status: "done",
    candidates,
    // Une candidate unique après filtrage est celle qu'on compare ; sinon l'écran demande.
    chosen_index: chosen != null ? 0 : candidates.length === 1 ? 0 : null,
    pages: args.pages,
    error_message: null,
  };
  await deps.writeAnalysis(result);
  return result;
}

/**
 * La recette est-elle relançable ? Pure : la callable et l'écran appliquent la
 * même règle (`recipe.dart`, `canRerunAnalysis`).
 *
 * Il faut un scan sous `scans/{created_by}/` et une origine `scan`. Une recette
 * d'avant le champ `origin` est un scan si elle porte un fichier source et
 * aucune adresse de page.
 */
export function rerunDenial(recipe: Record<string, unknown> | undefined): string | null {
  if (!recipe) return "Recette introuvable.";
  const owner = typeof recipe.created_by === "string" ? recipe.created_by : "";
  const file = typeof recipe.source_file_url === "string" ? recipe.source_file_url : "";
  if (!owner || !file) return "Cette recette n'a pas de scan original.";
  const origin = typeof recipe.origin === "string" ? recipe.origin : null;
  const hasUrl = typeof recipe.source_url === "string" && recipe.source_url.length > 0;
  const isScan = origin != null ? origin === "scan" : !hasUrl;
  if (!isScan) return "Cette recette ne vient pas d'un scan.";
  return null;
}
