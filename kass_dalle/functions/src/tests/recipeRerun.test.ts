/**
 * Relance de l'analyse d'une recette depuis son scan (ticket #243).
 *
 * Verrouille : le choix de la candidate sur une page à plusieurs recettes, la
 * règle d'éligibilité, la liste fermée des modèles, l'option de modèle de
 * `callModel` (limitée aux deux postes de relance), et l'absence d'écriture
 * dans la recette avant « Remplacer ».
 */

import { test, describe } from "node:test";
import assert from "node:assert/strict";

import {
  chooseCandidateIndex,
  indicesToTag,
  rerunDenial,
  runRerunAnalysis,
  RerunNothingFound,
  MAX_CANDIDATES,
  type AnalysisResult,
  type RerunDeps,
} from "../pipeline/recipeRerun";
import { applyModelOverride, DEFAULT_AI_ROUTING_POLICY, resolveAnthropicModel } from "../ai/router";
import { mimeTypeOfScan, readRerunModel, replacementFields } from "../callable/recipeRerunCallable";
import { ROUTABLE_FEATURES } from "../callable/aiRoutingCallable";
import type { AnalysisCandidate } from "../pipeline/recipeRerun";
import type { PageTranscription, TranscribedRecipe } from "../gemini/transcription";
import type { TaggedRecipe } from "../gemini/tagging";
import type { FidelityReport } from "../gemini/fidelity";

describe("chooseCandidateIndex", () => {
  test("une seule recette sur la page : c'est elle, même retitrée", () => {
    assert.equal(chooseCandidateIndex(["Tarte aux pommes maison"], "Tarte aux pommes"), 0);
  });
  test("une seule clé de titre correspond", () => {
    assert.equal(chooseCandidateIndex(["Soupe", "Tarte aux pommes"], "Tarte aux pommes"), 1);
  });
  test("aucune correspondance : l'écran demande", () => {
    assert.equal(chooseCandidateIndex(["Soupe", "Gâteau"], "Tarte"), null);
  });
  test("deux correspondances : l'écran demande", () => {
    assert.equal(chooseCandidateIndex(["Tarte", "Tarte"], "Tarte"), null);
  });
  test("titre de recette vide : l'écran demande", () => {
    assert.equal(chooseCandidateIndex(["Soupe", "Gâteau"], ""), null);
  });
});

describe("indicesToTag", () => {
  test("une candidate désignée : elle seule est balisée", () => {
    assert.deepEqual(indicesToTag(["a", "b", "c"], 1), [1]);
  });
  test("sans désignée : toutes, jusqu'au plafond", () => {
    const titles = Array.from({ length: MAX_CANDIDATES + 3 }, (_, i) => `r${i}`);
    assert.equal(indicesToTag(titles, null).length, MAX_CANDIDATES);
  });
});

describe("rerunDenial", () => {
  const base = { created_by: "u1", source_file_url: "scans/u1/p.jpg", origin: "scan" };
  test("scan avec origine scan : permis", () => assert.equal(rerunDenial(base), null));
  test("recette d'avant le champ origin avec fichier source : permis", () => {
    assert.equal(rerunDenial({ created_by: "u1", source_file_url: "scans/u1/p.jpg" }), null);
  });
  test("scan dissocié : refusé", () => {
    assert.notEqual(rerunDenial({ ...base, source_file_url: null }), null);
  });
  test("import par lien : refusé", () => {
    assert.notEqual(rerunDenial({ ...base, origin: "web" }), null);
  });
  test("ancienne recette avec adresse de page : refusée", () => {
    const { origin: _origin, ...old } = base;
    assert.notEqual(rerunDenial({ ...old, source_url: "https://x.fr/a" }), null);
  });
  test("recette absente : refusée", () => assert.notEqual(rerunDenial(undefined), null));
});

describe("modèle choisi à la relance", () => {
  test("« Réglage du poste » : null", () => {
    assert.equal(readRerunModel(undefined), null);
    assert.equal(readRerunModel(""), null);
  });
  test("un modèle de la liste est accepté", () => {
    assert.equal(readRerunModel("claude-opus-5"), "claude-opus-5");
  });
  test("un modèle hors liste est refusé (invalid-argument)", () => {
    assert.throws(() => readRerunModel("gpt-4"), { code: "invalid-argument" });
    assert.throws(() => readRerunModel(42), { code: "invalid-argument" });
  });
});

describe("option modelOverride de callModel", () => {
  const policy = DEFAULT_AI_ROUTING_POLICY;
  test("un poste de relance prend le modèle demandé, chez Claude", () => {
    const eff = applyModelOverride(policy, {
      correlationId: "c",
      feature: "rerun_transcription_page",
      modelOverride: "claude-opus-5",
    });
    assert.equal(resolveAnthropicModel(eff, "rerun_transcription_page"), "claude-opus-5");
    assert.equal(eff.features["rerun_transcription_page"], "anthropic");
  });
  test("la politique reçue n'est pas modifiée", () => {
    const before = JSON.stringify(policy);
    applyModelOverride(policy, {
      correlationId: "c",
      feature: "rerun_recipe_tagging",
      modelOverride: "claude-opus-5",
    });
    assert.equal(JSON.stringify(policy), before);
  });
  test("un autre poste ignore l'option", () => {
    const eff = applyModelOverride(policy, {
      correlationId: "c",
      feature: "transcription_page",
      modelOverride: "claude-opus-5",
    });
    assert.equal(eff, policy);
  });
  test("sans modèle demandé, rien ne change", () => {
    const eff = applyModelOverride(policy, { correlationId: "c", feature: "rerun_recipe_tagging" });
    assert.equal(eff, policy);
  });
  test("les deux postes de relance sont routables", () => {
    const ids = ROUTABLE_FEATURES.map((f) => f.id);
    assert.ok(ids.includes("rerun_transcription_page"));
    assert.ok(ids.includes("rerun_recipe_tagging"));
  });
});

describe("mimeTypeOfScan", () => {
  test("extensions relues", () => {
    assert.equal(mimeTypeOfScan("scans/u/p.JPG"), "image/jpeg");
    assert.equal(mimeTypeOfScan("scans/u/p.pdf"), "application/pdf");
    assert.equal(mimeTypeOfScan("scans/u/p.docx"), null);
  });
});

function recette(titre: string): TranscribedRecipe {
  return { titre, langue: "fr" } as unknown as TranscribedRecipe;
}

function fakeDeps(recettes: TranscribedRecipe[], writes: AnalysisResult[]): RerunDeps {
  return {
    transcribe: async () =>
      ({
        pageType: "recipe",
        titre: "",
        page: 1,
        raison: "",
        document: "",
        recettes,
      }) as PageTranscription,
    needsTranslation: () => false,
    translate: async (r) => r,
    tag: async (r) =>
      ({
        cooklang: `>> titre: ${r.titre}\n>> portions: 4\n\nMélanger @farine{200%g}.`,
        ingredients: [
          { nom: "farine", qte: "200", unite: "g", note: "", section: "", brut: "200 g de farine" },
        ],
      }) as unknown as TaggedRecipe,
    checkFidelity: () => ({ level: "ok", findings: [], rejette: false }) as FidelityReport,
    verbatim: (r) => r.titre,
    writeAnalysis: async (result) => {
      writes.push(result);
    },
  };
}

describe("runRerunAnalysis", () => {
  test("écrit une seule analyse, sans autre écriture", async () => {
    const writes: AnalysisResult[] = [];
    const result = await runRerunAnalysis({
      recipeTitle: "Crêpes",
      pages: 2,
      deps: fakeDeps([recette("Crêpes")], writes),
    });
    assert.equal(writes.length, 1);
    assert.equal(result.status, "done");
    assert.equal(result.chosen_index, 0);
    assert.equal(result.pages, 2);
    assert.equal(result.candidates[0].titre, "Crêpes");
    assert.equal(result.candidates[0].portions, 4);
  });
  test("page à deux recettes, titre qui correspond : une candidate balisée", async () => {
    const writes: AnalysisResult[] = [];
    const result = await runRerunAnalysis({
      recipeTitle: "Gâteau",
      pages: 1,
      deps: fakeDeps([recette("Soupe"), recette("Gâteau")], writes),
    });
    assert.equal(result.candidates.length, 1);
    assert.equal(result.candidates[0].titre, "Gâteau");
  });
  test("page à deux recettes, aucun titre ne correspond : l'écran demande", async () => {
    const writes: AnalysisResult[] = [];
    const result = await runRerunAnalysis({
      recipeTitle: "Tarte",
      pages: 1,
      deps: fakeDeps([recette("Soupe"), recette("Gâteau")], writes),
    });
    assert.equal(result.candidates.length, 2);
    assert.equal(result.chosen_index, null);
  });
  test("page sans recette : erreur, rien n'est écrit", async () => {
    const writes: AnalysisResult[] = [];
    const deps = fakeDeps([], writes);
    await assert.rejects(runRerunAnalysis({ recipeTitle: "x", pages: 1, deps }), RerunNothingFound);
    assert.equal(writes.length, 0);
  });
  test("une rupture de fidélité garde le texte recopié", async () => {
    const writes: AnalysisResult[] = [];
    const deps = fakeDeps([recette("Crêpes")], writes);
    deps.checkFidelity = () =>
      ({
        level: "rupture",
        findings: [{ message: "m", code: "c" }],
        rejette: true,
      }) as unknown as FidelityReport;
    deps.verbatim = () => ">> titre: Crêpes\n\nTexte du livre.";
    const result = await runRerunAnalysis({ recipeTitle: "Crêpes", pages: 1, deps });
    assert.equal(result.candidates[0].raw_cooklang, ">> titre: Crêpes\n\nTexte du livre.");
    assert.equal(result.candidates[0].fidelity_level, "rupture");
  });
});

describe("replacementFields", () => {
  const candidate = {
    titre: "Crêpes",
    raw_cooklang: "r",
    draft_cooklang: "d",
    portions: 4,
    prep_time: 10,
    cook_time: 20,
    rest_time: null,
    ingredients: [],
    ingredients_index: [],
    fidelity_level: null,
    fidelity_findings: [],
    origine: null,
    langue_origine: null,
  } as AnalysisCandidate;
  test("ne touche ni les annotations, ni le livre, ni la validation, ni les champs corrigés à la main", () => {
    const keys = Object.keys(replacementFields(candidate));
    for (const protectedKey of [
      "review_status",
      "book_id",
      "image_urls",
      "is_private",
      "created_by",
      "tags.contains",
      "tags.contains_manual",
      "tags.styles",
      "tags.styles_manual",
      "tags",
    ]) {
      assert.ok(!keys.includes(protectedKey), protectedKey);
    }
  });
  test("réécrit les champs de la lecture", () => {
    const keys = Object.keys(replacementFields(candidate));
    for (const k of [
      "draft_cooklang",
      "raw_cooklang",
      "ingredients",
      "ingredients_index",
      "portions",
    ]) {
      assert.ok(keys.includes(k), k);
    }
  });
});
