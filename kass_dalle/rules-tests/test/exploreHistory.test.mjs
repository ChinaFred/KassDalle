// Historique des idées de l'IA : users/{uid}/explore_history/{id}.
//
// Personnel : seul le titulaire le lit et l'écrit, et seulement s'il est
// éditeur ou administrateur. Un lecteur, un autre membre et un administrateur
// tiers n'y ont pas accès. La forme est bornée.

import { after, before, beforeEach, describe, it } from "node:test";
import { assertFails, assertSucceeds } from "@firebase/rules-unit-testing";
import firebase from "firebase/compat/app";
import "firebase/compat/firestore";
import { PERSONAS, as, createEnv, seedDocs, seedUsers } from "./helpers.mjs";

let env;

const { FieldValue } = firebase.firestore;
const db = (name) => as(env, name).firestore();

const EDITOR = PERSONAS.editor.uid;
const READER = PERSONAS.reader.uid;
const own = `users/${EDITOR}/explore_history/abc`;
const readerOwn = `users/${READER}/explore_history/abc`;

const idea = (n) => ({ titre: `Idée ${n}`, cooklang: "Cuire.", portions: 4 });
const entry = (over = {}) => ({
  query: "poulet curry",
  ideas: [idea(1), idea(2), idea(3)],
  saved: {},
  created_at: FieldValue.serverTimestamp(),
  ...over,
});

before(async () => {
  env = await createEnv();
});

after(async () => {
  await env.cleanup();
});

beforeEach(async () => {
  await env.clearFirestore();
  await seedUsers(env);
  await seedDocs(env, {
    [own]: { query: "q", ideas: [idea(1)], saved: {}, created_at: new Date() },
    [readerOwn]: { query: "q", ideas: [idea(1)], saved: {}, created_at: new Date() },
  });
});

describe("explore_history — historique personnel des idées de l'IA", () => {
  it("l'éditeur lit et écrit le sien", async () => {
    await assertSucceeds(db("editor").doc(own).get());
    await assertSucceeds(db("editor").doc(`users/${EDITOR}/explore_history/new`).set(entry()));
    await assertSucceeds(db("editor").doc(own).update({ "saved.0": "draft1" }));
    await assertSucceeds(db("editor").doc(own).delete());
  });

  it("l'administrateur écrit le sien", async () => {
    const path = `users/${PERSONAS.admin.uid}/explore_history/x`;
    await assertSucceeds(db("admin").doc(path).set(entry()));
  });

  it("un lecteur n'y a pas accès, même sous son propre compte", async () => {
    await assertFails(db("reader").doc(readerOwn).get());
    await assertFails(db("reader").doc(readerOwn).set(entry()));
  });

  it("ni un autre membre ni un administrateur ne lit celui d'un autre", async () => {
    await assertFails(db("admin").doc(own).get());
    await assertFails(db("otherReader").doc(own).get());
    await assertFails(db("admin").doc(own).set(entry()));
  });

  it("refuse une forme hors bornes", async () => {
    const path = `users/${EDITOR}/explore_history/bad`;
    await assertFails(db("editor").doc(path).set(entry({ query: "" })));
    await assertFails(db("editor").doc(path).set(entry({ query: "x".repeat(201) })));
    await assertFails(db("editor").doc(path).set(entry({ ideas: [] })));
    await assertFails(
      db("editor").doc(path).set(entry({ ideas: [idea(1), idea(2), idea(3), idea(4)] })),
    );
    await assertFails(db("editor").doc(path).set(entry({ extra: true })));
    await assertFails(db("editor").doc(path).set(entry({ created_at: "hier" })));
  });

  it("un update qui sort de la forme est refusé", async () => {
    await assertFails(db("editor").doc(own).update({ query: "" }));
    await assertFails(
      db("editor").doc(own).update({ saved: { 0: "a", 1: "b", 2: "c", 3: "d" } }),
    );
  });

  it("un lecteur ne modifie pas, mais peut supprimer ses restes", async () => {
    await assertFails(db("reader").doc(readerOwn).update({ "saved.0": "d" }));
    await assertSucceeds(db("reader").doc(readerOwn).delete());
  });

  it("personne ne supprime l'entrée d'un autre", async () => {
    await assertFails(db("admin").doc(own).delete());
    await assertFails(db("otherReader").doc(own).delete());
  });

  it("un visiteur non connecté n'a aucun accès", async () => {
    const anon = env.unauthenticatedContext().firestore();
    await assertFails(anon.doc(own).get());
    await assertFails(anon.doc(own).set(entry()));
  });
});
