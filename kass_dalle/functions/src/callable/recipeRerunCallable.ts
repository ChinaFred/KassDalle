/**
 * Relance de l'analyse d'une recette depuis son scan original : les entrées HTTPS.
 *
 * `startRecipeRerunFn` vérifie, avant tout appel de modèle : le rôle (éditeur
 * ou administrateur), le droit sur la recette (créateur ou administrateur),
 * l'existence du scan, le modèle choisi (liste fermée de
 * `ANTHROPIC_MODEL_CHOICES`), l'absence d'une relance en cours sur cette
 * recette et le plafond de 5 relances par jour. Elle crée alors le job
 * `recipeRerun` et le document `recipes/{id}/analyses/{runId}` (« en cours »).
 *
 * `applyRecipeRerunFn` tranche : « Remplacer » réécrit les seuls champs de la
 * lecture dans la recette, « Garder » supprime la copie. C'est la seule
 * écriture d'une relance dans `recipes/{id}`.
 *
 * Le client ne crée ni le job ni l'analyse : les règles Firestore les refusent.
 * Les issues attendues (relance déjà en cours, plafond atteint, scan
 * introuvable) sont des réponses, pas des erreurs.
 */

import { onCall, HttpsError } from "firebase-functions/v2/https";
import { getFirestore, FieldValue, Timestamp } from "firebase-admin/firestore";
import { getStorage } from "firebase-admin/storage";

import {
  COLL_PROCESSING_JOBS,
  COLL_RECIPES,
  COLL_RERUN_DAILY,
  MAX_CALLABLE_INSTANCES,
  REGION,
} from "../config";
import { requireEditor } from "./_auth";
import { assertCanModifyRecipe } from "./_recipeAccess";
import { spendDay } from "../ai/budget";
import { logInfo, newScanId } from "../logging";
import { ANTHROPIC_MODEL_CHOICES } from "./aiRoutingCallable";
import { titleKey } from "../pipeline/duplicateDetection";
import { ORIGINAL_TEXT_DOC_ID, SUBCOLL_ORIGINAL_TEXT } from "../pipeline/originalText";
import {
  RERUN_DAILY_LIMIT,
  RERUN_JOB_TYPE,
  RERUN_STALE_MS,
  SUBCOLL_ANALYSES,
  rerunDenial,
  type AnalysisCandidate,
} from "../pipeline/recipeRerun";
import { readAdditionalFileUrls } from "../pipeline/jobPages";
import {
  StoragePathRefusedError,
  promotedScanPrefix,
  resolveAllowedStoragePath,
  storageEmulatorActive,
} from "../utils/storagePath";

const ALLOWED_ORIGINS = [
  "https://kassdale-6d948.web.app",
  "https://kassdale-6d948.firebaseapp.com",
];

const opts = {
  region: REGION,
  cors: ALLOWED_ORIGINS,
  maxInstances: MAX_CALLABLE_INSTANCES,
  timeoutSeconds: 60,
};

/** Message d'une relance déjà en cours sur la recette. */
export const RERUN_ALREADY_RUNNING_MESSAGE = "Une analyse de cette recette est déjà en cours.";

/** Message d'un scan absent du bucket. */
export const RERUN_SCAN_MISSING_MESSAGE = "Le scan original est introuvable.";

/** Type MIME d'un scan, lu sur l'extension du fichier. `null` : format non relu. */
export function mimeTypeOfScan(path: string): string | null {
  const dot = path.lastIndexOf(".");
  const ext = dot < 0 ? "" : path.slice(dot + 1).toLowerCase();
  switch (ext) {
    case "jpg":
    case "jpeg":
      return "image/jpeg";
    case "png":
      return "image/png";
    case "pdf":
      return "application/pdf";
    case "txt":
      return "text/plain";
    default:
      return null;
  }
}

/**
 * Modèle reçu de l'écran : `null` pour « Réglage du poste », sinon un
 * identifiant de la liste fermée. Tout autre texte est refusé.
 */
export function readRerunModel(value: unknown): string | null {
  if (value == null || value === "") return null;
  if (typeof value !== "string") {
    throw new HttpsError("invalid-argument", "Modèle invalide.");
  }
  const id = value.trim();
  if (!ANTHROPIC_MODEL_CHOICES.some((m) => m.id === id)) {
    throw new HttpsError("invalid-argument", "Modèle inconnu.");
  }
  return id;
}

function counterRef(uid: string) {
  return getFirestore()
    .collection(COLL_RERUN_DAILY)
    .doc(`${uid}_${spendDay(new Date())}`);
}

function readCount(data: FirebaseFirestore.DocumentData | undefined): number {
  const n = data?.count;
  return typeof n === "number" && Number.isFinite(n) && n > 0 ? n : 0;
}

/** Une analyse en cours depuis moins de `RERUN_STALE_MS`. */
function isLiveRun(data: FirebaseFirestore.DocumentData, nowMs: number): boolean {
  if (data.status !== "running") return false;
  const at = data.updated_at instanceof Timestamp ? data.updated_at.toMillis() : 0;
  return nowMs - at < RERUN_STALE_MS;
}

export const startRecipeRerunFn = onCall(opts, async (req) => {
  const ctx = await requireEditor(req, "recipe_rerun");
  const data = (req.data ?? {}) as Record<string, unknown>;
  const recipeId = typeof data.recipeId === "string" ? data.recipeId.trim() : "";
  if (!recipeId || recipeId.includes("/")) {
    throw new HttpsError("invalid-argument", "Recette invalide.");
  }
  const model = readRerunModel(data.model);

  const db = getFirestore();
  const recipeRef = db.collection(COLL_RECIPES).doc(recipeId);
  const recipeSnap = await recipeRef.get();
  const recipe = recipeSnap.exists ? (recipeSnap.data() as Record<string, unknown>) : undefined;
  if (!recipe) throw new HttpsError("not-found", "Recette introuvable.");
  await assertCanModifyRecipe(recipe, ctx.userId);
  const denial = rerunDenial(recipe);
  if (denial) throw new HttpsError("failed-precondition", denial);

  // Le fichier se lit sous le dossier du créateur de la recette, pas sous celui
  // de l'appelant : un administrateur relance la recette d'un autre membre.
  const owner = recipe.created_by as string;
  const bucketName = getStorage().bucket().name;
  const resolve = (ref: string): string =>
    resolveAllowedStoragePath(ref, [promotedScanPrefix(owner)], {
      bucketName,
      allowEmulator: storageEmulatorActive(),
    });
  let primaryPath: string;
  let additionalPaths: string[];
  try {
    primaryPath = resolve(recipe.source_file_url as string);
    additionalPaths = readAdditionalFileUrls(recipe.additional_source_file_urls).map(resolve);
  } catch (err) {
    if (err instanceof StoragePathRefusedError) {
      throw new HttpsError("failed-precondition", "Cette recette n'a pas de scan original.");
    }
    throw err;
  }
  const mimeType = mimeTypeOfScan(primaryPath);
  if (!mimeType) {
    throw new HttpsError("failed-precondition", "Le format du scan original n'est pas relu.");
  }
  // Avant tout appel de modèle : un scan supprimé à la main ne coûte rien.
  for (const path of [primaryPath, ...additionalPaths]) {
    const [exists] = await getStorage().bucket().file(path).exists();
    if (!exists) return { status: "scan_missing", message: RERUN_SCAN_MISSING_MESSAGE };
  }

  const analyses = recipeRef.collection(SUBCOLL_ANALYSES);
  const counter = counterRef(ctx.userId);
  const jobRef = db.collection(COLL_PROCESSING_JOBS).doc();
  const runRef = analyses.doc();
  const scanId = newScanId();
  const titre = typeof recipe.titre === "string" ? recipe.titre : "";
  const outcome = await db.runTransaction(async (tx) => {
    // Lu dans la transaction : deux appels simultanés ne partent pas ensemble
    // (la seconde transaction est rejouée et voit l'analyse « en cours »).
    const existing = await tx.get(analyses);
    if (existing.docs.some((d) => isLiveRun(d.data(), Date.now()))) {
      return { queued: false as const, reason: "already_running" as const };
    }
    const used = readCount((await tx.get(counter)).data());
    if (used >= RERUN_DAILY_LIMIT) return { queued: false as const, reason: "quota" as const };
    const now = Timestamp.now();
    tx.set(
      counter,
      {
        uid: ctx.userId,
        day: spendDay(new Date()),
        count: FieldValue.increment(1),
        updated_at: now,
      },
      { merge: true },
    );
    // La relance précédente non tranchée est remplacée par celle-ci.
    for (const old of existing.docs) tx.delete(old.ref);
    tx.set(runRef, {
      status: "running",
      recipe_id: recipeId,
      recipe_titre: titre,
      recipe_created_by: owner,
      requested_by: ctx.userId,
      job_id: jobRef.id,
      model,
      candidates: [],
      chosen_index: null,
      pages: 1 + additionalPaths.length,
      recipe_updated_at: recipe.updated_at ?? null,
      error_message: null,
      created_at: now,
      updated_at: now,
    });
    tx.set(jobRef, {
      type: RERUN_JOB_TYPE,
      status: "queued",
      created_by: ctx.userId,
      created_at: now,
      updated_at: now,
      file_name: (recipe.source_file_name as string | undefined) ?? titre,
      file_url: primaryPath,
      mime_type: mimeType,
      additional_file_urls: additionalPaths,
      source_owner: owner,
      recipe_id: recipeId,
      analysis_id: runRef.id,
      model,
      titre: titre || null,
      book_id: null,
      created_recipe_ids: [],
      created_book_id: null,
      error_message: null,
      import_illustrations: false,
      scan_id: scanId,
    });
    return { queued: true as const };
  });
  if (!outcome.queued && outcome.reason === "already_running") {
    return { status: "already_running", message: RERUN_ALREADY_RUNNING_MESSAGE };
  }
  if (!outcome.queued) {
    return {
      status: "quota_exceeded",
      limit: RERUN_DAILY_LIMIT,
      message: `Vous avez atteint ${RERUN_DAILY_LIMIT} relances aujourd'hui.`,
    };
  }

  await logInfo({
    message: "Relance d'analyse mise en file",
    userId: ctx.userId,
    correlationId: ctx.correlationId,
    scanId,
    jobId: jobRef.id,
    feature: "recipe_rerun",
    moduleType: "IMPORT",
    extra: {
      recipeId,
      runId: runRef.id,
      model: model ?? "poste",
      pages: 1 + additionalPaths.length,
    },
  });
  return { status: "queued", runId: runRef.id, jobId: jobRef.id };
});

/** Champs de la recette réécrits par « Remplacer ». Rien d'autre n'est touché. */
export function replacementFields(candidate: AnalysisCandidate): Record<string, unknown> {
  return {
    titre: candidate.titre,
    titre_key: titleKey(candidate.titre),
    raw_cooklang: candidate.raw_cooklang,
    draft_cooklang: candidate.draft_cooklang,
    portions: candidate.portions,
    ingredients: candidate.ingredients,
    ingredients_index: candidate.ingredients_index,
    "tags.prep_time": candidate.prep_time,
    "tags.cook_time": candidate.cook_time,
    "tags.rest_time": candidate.rest_time,
    ...(candidate.fidelity_level
      ? { fidelity_level: candidate.fidelity_level, fidelity_findings: candidate.fidelity_findings }
      : { fidelity_level: FieldValue.delete(), fidelity_findings: FieldValue.delete() }),
    ...(candidate.langue_origine
      ? { langue_origine: candidate.langue_origine }
      : { langue_origine: FieldValue.delete() }),
    updated_at: FieldValue.serverTimestamp(),
    ai_processed_at: FieldValue.serverTimestamp(),
  };
}

export const applyRecipeRerunFn = onCall(opts, async (req) => {
  const ctx = await requireEditor(req, "recipe_rerun_apply");
  const data = (req.data ?? {}) as Record<string, unknown>;
  const recipeId = typeof data.recipeId === "string" ? data.recipeId.trim() : "";
  const runId = typeof data.runId === "string" ? data.runId.trim() : "";
  const decision = data.decision;
  if (!recipeId || !runId || recipeId.includes("/") || runId.includes("/")) {
    throw new HttpsError("invalid-argument", "Analyse invalide.");
  }
  if (decision !== "replace" && decision !== "keep") {
    throw new HttpsError("invalid-argument", "Décision inconnue.");
  }

  const db = getFirestore();
  const recipeRef = db.collection(COLL_RECIPES).doc(recipeId);
  const runRef = recipeRef.collection(SUBCOLL_ANALYSES).doc(runId);
  const [recipeSnap, runSnap] = await Promise.all([recipeRef.get(), runRef.get()]);
  if (!runSnap.exists) throw new HttpsError("not-found", "Analyse introuvable.");
  const run = runSnap.data() as Record<string, unknown>;

  // « Garder » s'ouvre à qui a lancé la relance, même si la recette a disparu.
  if (!recipeSnap.exists) {
    if (run.requested_by !== ctx.userId) await assertCanModifyRecipe(undefined, ctx.userId);
    await runRef.delete();
    return { status: "kept" };
  }
  const recipe = recipeSnap.data() as Record<string, unknown>;
  await assertCanModifyRecipe(recipe, ctx.userId);

  if (decision === "keep") {
    await runRef.delete();
    return { status: "kept" };
  }

  if (run.status !== "done") {
    throw new HttpsError("failed-precondition", "L'analyse n'est pas terminée.");
  }
  const candidates = Array.isArray(run.candidates) ? (run.candidates as AnalysisCandidate[]) : [];
  const stored = typeof run.chosen_index === "number" ? run.chosen_index : null;
  const asked =
    typeof data.candidateIndex === "number" && Number.isInteger(data.candidateIndex)
      ? data.candidateIndex
      : null;
  const index = stored ?? asked;
  if (index == null || index < 0 || index >= candidates.length) {
    throw new HttpsError("invalid-argument", "Choisissez la recette à comparer.");
  }
  const candidate = candidates[index];

  // La recette a changé depuis le lancement : « Remplacer » efface ces
  // modifications. L'écran l'affiche ; le serveur exige que l'appelant l'ait
  // reconnu (`acknowledgeChanges`).
  const launchedAt = run.recipe_updated_at;
  const nowAt = recipe.updated_at;
  const changed =
    launchedAt instanceof Timestamp && nowAt instanceof Timestamp
      ? nowAt.toMillis() > launchedAt.toMillis()
      : false;
  if (changed && data.acknowledgeChanges !== true) {
    return {
      status: "recipe_changed",
      message: "La recette a changé depuis le lancement de l'analyse.",
    };
  }

  const batch = db.batch();
  batch.update(recipeRef, replacementFields(candidate));
  const originRef = recipeRef.collection(SUBCOLL_ORIGINAL_TEXT).doc(ORIGINAL_TEXT_DOC_ID);
  if (candidate.origine) {
    batch.set(originRef, { ...candidate.origine, created_at: FieldValue.serverTimestamp() });
  } else {
    batch.delete(originRef);
  }
  batch.delete(runRef);
  await batch.commit();

  await logInfo({
    message: "Relance d'analyse appliquée : recette remplacée",
    userId: ctx.userId,
    correlationId: ctx.correlationId,
    feature: "recipe_rerun_apply",
    moduleType: "IMPORT",
    extra: { recipeId, runId, candidateIndex: index },
  });
  return { status: "replaced" };
});
