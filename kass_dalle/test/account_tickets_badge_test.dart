import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kass_dalle/features/auth/presentation/auth_providers.dart';
import 'package:kass_dalle/features/tickets/domain/ticket.dart';
import 'package:kass_dalle/features/tickets/domain/ticket_launch.dart';
import 'package:kass_dalle/features/tickets/presentation/tickets_providers.dart';

Ticket _ticket(String id, String status, {Object? seen}) => Ticket.fromMap(id, {
  'type': 'bug',
  'title': 'Un titre',
  'description': 'Une description',
  'screen': '/planning',
  'app_version': '0.23.78',
  'platform': 'android',
  'author_uid': 'u1',
  'status': status,
  'status_changed_at': Timestamp.fromDate(DateTime.utc(2026, 10, 15, 10)),
  'seen_by_author_at': seen,
});

Future<int> _count(
  List<Ticket> mine,
  Set<String> toProcess, {
  bool admin = true,
}) async {
  final container = ProviderContainer(
    overrides: [
      isAdminProvider.overrideWithValue(admin),
      myTicketsProvider.overrideWith((ref) => Stream.value(mine)),
      adminTicketsToProcessIdsProvider.overrideWith(
        (ref) => Stream.value(toProcess),
      ),
    ],
  );
  addTearDown(container.dispose);
  container.listen(accountTicketsBadgeCountProvider, (_, _) {});
  await pumpEventQueue();
  return container.read(accountTicketsBadgeCountProvider);
}

void main() {
  test('administrateur : seuls les tickets à traiter comptent', () async {
    final n = await _count(
      [_ticket('a', 'received'), _ticket('b', 'delivered')],
      {'a', 'c'},
    );
    expect(n, 2);
  });

  test('administrateur : ses tickets non lus seuls ne donnent rien', () async {
    expect(await _count([_ticket('b', 'delivered')], {}), 0);
  });

  test('membre : les tickets non lus comptent, pas les autres', () async {
    final n = await _count(
      [_ticket('a', 'received'), _ticket('b', 'delivered')],
      {'a', 'c'},
      admin: false,
    );
    expect(n, 2);
  });

  test('membre : un ticket lu ne compte pas', () async {
    final seen = Timestamp.fromDate(DateTime.utc(2026, 10, 15, 11));
    expect(
      await _count([_ticket('a', 'in_progress', seen: seen)], {}, admin: false),
      0,
    );
  });

  test('un envoi en cours ne compte pas', () async {
    expect(await _count([_ticket('a', 'sending')], {}, admin: false), 0);
  });

  group('lancement en cours', () {
    TicketLaunch launch(String action, String from, DateTime retry) =>
        TicketLaunch.fromMap({
          'id': 'l1',
          'action': action,
          'launched_at': Timestamp.fromDate(
            DateTime.now().subtract(const Duration(minutes: 5)),
          ),
          'outcome': 'launched',
          'from_status': from,
          'retry_after': Timestamp.fromDate(retry),
        })!;

    Future<(ProviderContainer, int Function())> setup(
      List<Ticket> tickets,
      Map<String, List<TicketLaunch>?> launches,
    ) async {
      final container = ProviderContainer(
        overrides: [
          isAdminProvider.overrideWithValue(true),
          myTicketsProvider.overrideWith((ref) => Stream.value(const [])),
          adminTicketsProvider.overrideWith((ref) => Stream.value(tickets)),
          adminTicketsToProcessIdsProvider.overrideWith(
            (ref) => Stream.value({for (final t in tickets) t.id}),
          ),
          ticketLaunchesProvider.overrideWith((ref, id) {
            final l = launches[id];
            return l == null
                ? Stream<List<TicketLaunch>?>.error(StateError('illisible'))
                : Stream.value(l);
          }),
          ticketAnalysisProvider.overrideWith((ref, id) => Stream.value(null)),
        ],
      );
      addTearDown(container.dispose);
      container.listen(accountTicketsBadgeCountProvider, (_, _) {});
      await pumpEventQueue();
      return (
        container,
        () => container.read(accountTicketsBadgeCountProvider),
      );
    }

    final future = DateTime.now().add(const Duration(hours: 1));

    test('analyse en cours sur un ticket Reçu : non compté', () async {
      final (_, count) = await setup(
        [_ticket('a', 'received')],
        {
          'a': [launch('analyse', 'received', future)],
        },
      );
      expect(count(), 0);
    });

    test('développement en cours sur un ticket Validé : non compté', () async {
      final (_, count) = await setup(
        [_ticket('a', 'validated')],
        {
          'a': [launch('developpement', 'validated', future)],
        },
      );
      expect(count(), 0);
    });

    test('échéance passée : le ticket est compté', () async {
      final (_, count) = await setup(
        [_ticket('a', 'validated')],
        {
          'a': [
            launch(
              'developpement',
              'validated',
              DateTime.now().subtract(const Duration(minutes: 1)),
            ),
          ],
        },
      );
      expect(count(), 1);
    });

    test('historique en erreur : le ticket reste compté', () async {
      final (_, count) = await setup([_ticket('a', 'received')], {'a': null});
      expect(count(), 1);
    });

    test('le minuteur ramène le ticket à l\'échéance', () async {
      final (_, count) = await setup(
        [_ticket('a', 'validated')],
        {
          'a': [
            launch(
              'developpement',
              'validated',
              DateTime.now().add(const Duration(milliseconds: 300)),
            ),
          ],
        },
      );
      expect(count(), 0);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      await pumpEventQueue();
      expect(count(), 1);
    });

    test('filtre « À traiter » : exclut les lancements en cours', () {
      final tickets = [_ticket('a', 'received'), _ticket('b', 'received')];
      final shown = filterAdminTickets(
        tickets,
        status: kAdminTicketTodoFilter,
        type: null,
        runningLaunchIds: {'a'},
      );
      expect(shown.map((t) => t.id), ['b']);
    });
  });
}
