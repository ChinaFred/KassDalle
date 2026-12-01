import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';

import '../../../core/services/error_report_service.dart';
import '../domain/explore_history.dart';

/// Historique des idées de l'IA d'un compte : `users/{uid}/explore_history`.
///
/// Personnel et borné : 3 jours, 10 entrées. Les entrées périmées sont
/// ignorées à la lecture et supprimées au passage. Toute erreur est rapportée
/// et ne bloque jamais l'affichage des idées.
class ExploreHistoryRepository {
  final FirebaseFirestore _firestore;
  final ErrorReportService _errorReportService;

  ExploreHistoryRepository({
    FirebaseFirestore? firestore,
    ErrorReportService? errorReportService,
  }) : _firestore = firestore ?? FirebaseFirestore.instance,
       _errorReportService =
           errorReportService ?? ErrorReportService(firestore: firestore);

  CollectionReference<Map<String, dynamic>> _col(String uid) =>
      _firestore.collection('users').doc(uid).collection('explore_history');

  /// Les entrées valables, la plus récente d'abord. Lève en cas d'échec de
  /// lecture : l'écran affiche « Historique indisponible » et « Réessayer ».
  Future<List<ExploreHistoryEntry>> load(String uid, {DateTime? now}) async {
    final at = now ?? DateTime.now();
    final snap = await _col(uid)
        .orderBy('created_at', descending: true)
        .limit(kExploreHistoryMaxEntries * 3)
        .get();
    final kept = <ExploreHistoryEntry>[];
    final stale = <DocumentReference<Map<String, dynamic>>>[];
    for (final doc in snap.docs) {
      final created = doc.data()['created_at'];
      final entry = created is Timestamp
          ? ExploreHistoryEntry.fromMap(doc.id, doc.data(), created.toDate())
          : null;
      if (entry == null ||
          entry.isExpiredAt(at) ||
          kept.length >= kExploreHistoryMaxEntries) {
        stale.add(doc.reference);
      } else {
        kept.add(entry);
      }
    }
    if (stale.isNotEmpty) unawaited(_delete(uid, stale));
    return kept;
  }

  /// Enregistre un lot d'idées. Même requête : l'entrée est remplacée.
  Future<void> record(String uid, ExploreHistoryEntry entry) async {
    try {
      await _col(uid).doc(entry.id).set({
        ...entry.toMap(),
        'created_at': Timestamp.fromDate(entry.createdAt),
      });
    } catch (e, st) {
      _report('explore_history_record', e, st, uid);
    }
  }

  /// Note le brouillon d'une idée enregistrée.
  Future<void> markSaved(
    String uid,
    String entryId,
    int ideaIndex,
    String draftId,
  ) async {
    try {
      await _col(uid).doc(entryId).update({'saved.$ideaIndex': draftId});
    } catch (e, st) {
      _report('explore_history_mark_saved', e, st, uid);
    }
  }

  /// Supprime les entrées données (au plus 500 par lot Firestore).
  Future<void> removeAll(String uid, Iterable<String> ids) async {
    await _delete(uid, [for (final id in ids) _col(uid).doc(id)]);
  }

  Future<void> _delete(
    String uid,
    List<DocumentReference<Map<String, dynamic>>> refs,
  ) async {
    try {
      final batch = _firestore.batch();
      for (final ref in refs) {
        batch.delete(ref);
      }
      await batch.commit();
    } catch (e, st) {
      _report('explore_history_delete', e, st, uid);
    }
  }

  void _report(String feature, Object e, StackTrace st, String uid) {
    unawaited(
      _errorReportService.reportError(
        feature: feature,
        error: e,
        stackTrace: st,
        context: {'uid': uid},
      ),
    );
  }
}
