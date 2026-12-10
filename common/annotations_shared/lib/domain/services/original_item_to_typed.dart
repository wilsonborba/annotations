/// Lossless resource references and text formatting for a formal representation.
/// Coordinates belong to Original; managed file IDs continue to use the same
/// local store and authenticated source owner when the pair is synced.
List<Map<String, Object?>> originalItemToTyped(Map<String, Object?> item) {
  final id = 'blk_${item['id']}';
  switch (item['kind']) {
    case 'text':
      return [
        {'id': id, 'kind': 'paragraph', 'spans': item['spans']},
      ];
    case 'image':
      return [
        {'id': id, 'kind': 'figure', 'file_id': item['file_id']},
      ];
    case 'table':
      final columns = (item['columns'] as List).cast<Map>();
      return [
        {
          'id': id,
          'kind': 'table',
          'header': item['header'] == true,
          'rows': [
            if (item['header'] == true)
              {
                'cells': [
                  for (final column in columns)
                    {
                      'spans': [
                        {'text': column['name'], 'bold': true},
                      ],
                    },
                ],
              },
            for (final row in (item['rows'] as List).cast<Map>())
              {
                'cells': [
                  for (final cell in (row['cells'] as List).cast<Map>())
                    {'spans': cell['spans']},
                ],
              },
          ],
        },
      ];
    case 'file_card':
    case 'csv_table':
    case 'pdf_preview':
    case 'link_card':
    case 'website_card':
    case 'youtube_card':
    case 'task_card':
    case 'quiz_card':
    case 'reports_embed':
      return [
        {
          for (final entry in item.entries)
            if (!const {'x', 'y', 'width', 'height', 'id'}.contains(entry.key))
              entry.key: entry.value,
          'id': id,
        },
      ];
    default:
      throw FormatException('Unsupported formal resource: ${item['kind']}');
  }
}
