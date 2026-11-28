import 'package:flutter_test/flutter_test.dart';
import 'package:kass_dalle/features/tickets/domain/ticket_analysis.dart';

void main() {
  const body = '''## Analyse

Texte.

### Questions pour l'administrateur

1. Première question ?
2. Deuxième question
   sur deux lignes ?
3) Troisième ?

### Autre

1. Pas une question.
''';

  group('ticketAnalysisQuestions', () {
    test('extrait les éléments de la liste, lignes de suite réunies', () {
      expect(ticketAnalysisQuestions(body), [
        'Première question ?',
        'Deuxième question sur deux lignes ?',
        'Troisième ?',
      ]);
    });

    test('s\'arrête à --- ', () {
      expect(
        ticketAnalysisQuestions(
          "### Questions pour l'administrateur\n\n1. A ?\n\n---\n_Generated_",
        ),
        ['A ?'],
      );
    });

    test('ancien titre ou absence de section : liste vide', () {
      expect(
        ticketAnalysisQuestions('### Questions à trancher\n\n1. A ?'),
        isEmpty,
      );
      expect(ticketAnalysisQuestions('## Analyse\n\nRien.'), isEmpty);
      expect(ticketAnalysisQuestions(''), isEmpty);
    });
  });

  group('ticketAnswerWithQuestions', () {
    test('champ vide : questions citées, chacune suivie d\'une ligne vide', () {
      expect(
        ticketAnswerWithQuestions('', ['A ?', 'B ?'], maxChars: 4000),
        '> 1. A ?\n\n> 2. B ?\n\n',
      );
    });

    test('champ rempli : texte gardé, questions ajoutées à la fin', () {
      expect(
        ticketAnswerWithQuestions('Bonjour', ['A ?'], maxChars: 4000),
        'Bonjour\n\n> 1. A ?\n\n',
      );
    });

    test('dépassement : null', () {
      expect(ticketAnswerWithQuestions('', ['A' * 50], maxChars: 40), isNull);
    });
  });
}
