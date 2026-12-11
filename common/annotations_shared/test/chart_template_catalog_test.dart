import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reports_view/reports_view.dart';
import 'package:annotations_shared/domain/models/reports_embed_data.dart';
import 'package:annotations_shared/presentation/frontend/components/reports_embed_card.dart';
import 'package:annotations_shared/presentation/frontend/components/scope.dart';
import 'package:annotations_shared/domain/services/preferences.dart';
import 'fixtures.dart';

void main() {
  final presets =
      (jsonDecode(File('../../scripts/chart_templates.json').readAsStringSync())
              as List)
          .cast<Map<String, dynamic>>();
  for (final preset in presets) {
    testWidgets(
      'published chart contract renders ${preset['template_id']} v${preset['version']}',
      (
      tester,
    ) async {
      final template = VisualTemplate.fromJson({
        ...preset,
        'title': preset['title']['en'],
      });
      final mapping = <String, List<String>>{};
      final fields = <Map<String, Object?>>[];
      for (final slot in template.slots) {
        mapping[slot.slotName] = [slot.slotName];
        fields.add({
          'name': slot.slotName,
          'type': slot.role == 'measure' ? 'float' : 'string',
          'role': slot.role == 'measure' ? 'measure' : 'dimension',
        });
      }
      final raw = {
        'dataset_id': 'chart',
        'title': preset['title']['en'],
        'can_view': true,
        'fields': fields,
        'rows': [
          for (var i = 0; i < 4; i++)
            {
              for (final field in fields)
                field['name']! as String: field['type'] == 'float'
                    ? (i + fields.indexOf(field) + 1).toDouble()
                    : field['name'] == 'series'
                    ? (i.isEven ? 'One' : 'Two')
                    : 'Month ${i ~/ 2 + 1}',
            },
        ],
        'offset': 0,
        'limit': 100,
        'total_rows': 4,
        'lineage': {
          'calculation_id': 'source',
          'calculation_version': 1,
          'calculated_at': '2026-12-10T00:00:00Z',
        },
      };
      final unbound = DatasetPage.fromJson(raw);
      final binding = CardVisualBinding(
        template: template.templateId,
        version: template.version,
        mapping: mapping,
      );
      expect(
        TemplateValidator.validate(
          template,
          binding,
          unbound.descriptor,
        ).isValid,
        isTrue,
      );
      final page = DatasetPage(
        descriptor: unbound.descriptor,
        rows: unbound.rows,
        offset: 0,
        limit: 100,
        totalRows: 4,
        lineage: unbound.lineage,
        visual: binding,
        visualTemplate: template,
      );
      final preferences = Preferences();
      await tester.pumpWidget(
        AppScope(
          preferences: preferences,
          service: fixtureService(),
          child: MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600,
                height: 400,
                child: ReportsEmbedCard(
                  data: ReportsEmbedData(
                    state: ReportsEmbedState.readable,
                    reference: null,
                    descriptor: page.descriptor,
                    page: page,
                  ),
                  loading: false,
                  snapshot: false,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      preferences.dispose();
    });
  }
}
