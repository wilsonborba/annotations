import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import '../../../../dal/remote/api_adapter.dart';
import '../../../../domain/services/instant_session_api.dart';
import '../../components/scope.dart';

/// Only the authenticated creator of the current room generation sees this action.
/// No visit signals are emitted: history reads the existing gateway telemetry.
class VisitorHistoryButton extends StatefulWidget {
  const VisitorHistoryButton({super.key, required this.code});
  final String code;
  @override
  State<VisitorHistoryButton> createState() => _VisitorHistoryButtonState();
}

class _VisitorHistoryButtonState extends State<VisitorHistoryButton> {
  String? _binding;
  InstantSessionApi? _api;
  @override
  void dispose() {
    _api?.dispose();
    super.dispose();
  }

  Future<bool>? _manager;
  @override
  Widget build(BuildContext context) {
    final scope = AppScope.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([scope.account, scope.installed]),
      builder: (context, _) {
        final signedIn =
            scope.account?.signedIn ?? scope.installed?.signedIn ?? false;
        final owner =
            scope.account?.userUuidId ?? scope.installed?.userUuidId ?? '';
        final binding = '$signedIn:$owner:${widget.code}';
        if (_binding != binding) {
          _binding = binding;
          _manager = signedIn
              ? _check(
                  _api ??= InstantSessionApi(
                    scope.service.api,
                    scope.installed,
                  ),
                )
              : null;
        }
        if (!signedIn) return const SizedBox.shrink();
        return FutureBuilder<bool>(
          future: _manager,
          builder: (context, snapshot) => snapshot.data == true
              ? TextButton.icon(
                  key: const Key('instant-visitor-history'),
                  icon: const Icon(Icons.insights_outlined, size: 18),
                  label: Text(context.tr('visitorHistory')),
                  onPressed: () => showDialog<void>(
                    context: context,
                    builder: (_) => VisitorHistoryDialog(
                      code: widget.code,
                      owner: owner,
                      api: _api!,
                    ),
                  ),
                )
              : const SizedBox.shrink(),
        );
      },
    );
  }

  Future<bool> _check(ApiAdapter api) async {
    try {
      await api.request('/me/instant/${widget.code}/manager');
      return true;
    } catch (_) {
      return false;
    }
  }
}

class VisitorHistoryDialog extends StatefulWidget {
  const VisitorHistoryDialog({
    super.key,
    required this.code,
    required this.owner,
    required this.api,
  });
  final String code, owner;
  final ApiAdapter api;
  @override
  State<VisitorHistoryDialog> createState() => _VisitorHistoryDialogState();
}

class _VisitorHistoryDialogState extends State<VisitorHistoryDialog> {
  int _page = 1, _request = 0;
  String _account = 'all', _sort = 'newest';
  List<Map<String, dynamic>> _rows = [];
  bool _loading = true, _more = false, _failed = false, _incomplete = false;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_request == 0) _load();
  }

  Future<void> _load() async {
    final request = ++_request;
    setState(() {
      _loading = true;
      _failed = false;
      _rows = [];
    });
    try {
      final data = await widget.api.request(
        '/me/instant/${widget.code}/visitors',
        query: {
          'page': '$_page',
          'limit': '25',
          'account': _account,
          'sort': _sort,
        },
      );
      if (!mounted || request != _request) return;
      setState(() {
        _rows = [
          for (final row in data['items'] as List)
            Map<String, dynamic>.from(row as Map),
        ];
        _more = data['has_more'] == true;
        _incomplete = data['association_complete'] == false;
        _loading = false;
      });
    } catch (_) {
      if (mounted && request == _request) {
        setState(() {
          _failed = true;
          _loading = false;
        });
      }
    }
  }

  String _time(BuildContext context, dynamic value) {
    final date = DateTime.tryParse('$value')?.toLocal();
    if (date == null) return '—';
    final local = MaterialLocalizations.of(context);
    return '${local.formatMediumDate(date)} ${local.formatTimeOfDay(TimeOfDay.fromDateTime(date), alwaysUse24HourFormat: true)}';
  }

  @override
  Widget build(BuildContext context) {
    // Shell language is independent of MaterialApp's default. Scope the stock
    // delegates to this dialog, preserving the rest of the application's locale.
    final locale = switch (AppScope.of(context).preferences.locale) {
      'pt-BR' => const Locale('pt', 'BR'),
      'th' => const Locale('th'),
      _ => const Locale('en'),
    };
    return Localizations.override(
      context: context,
      locale: locale,
      delegates: GlobalMaterialLocalizations.delegates,
      child: Builder(builder: _buildDialog),
    );
  }

  Widget _buildDialog(BuildContext context) {
    final scope = AppScope.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([scope.account, scope.installed]),
      builder: (context, _) {
        final signedIn =
            scope.account?.signedIn ?? scope.installed?.signedIn ?? false;
        final owner =
            scope.account?.userUuidId ?? scope.installed?.userUuidId ?? '';
        final authorized = signedIn && owner == widget.owner;
        return Dialog(
          insetPadding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 24,
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1160, maxHeight: 720),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          context.tr('visitorHistory'),
                          style: Theme.of(context).textTheme.headlineSmall,
                        ),
                      ),
                      IconButton(
                        constraints: const BoxConstraints.tightFor(
                          width: 48,
                          height: 48,
                        ),
                        tooltip: context.tr('close'),
                        onPressed: () => Navigator.pop(context),
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  if (!authorized)
                    Text(context.tr('signIn'))
                  else ...[
                    Expanded(
                      child: SingleChildScrollView(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(
                              context.tr('visitorEvidenceNote'),
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                            if (_incomplete)
                              Text(context.tr('visitorIncomplete')),
                            const SizedBox(height: 20),
                            Wrap(
                              spacing: 20,
                              runSpacing: 12,
                              children: [
                                SizedBox(
                                  width: 220,
                                  child: DropdownButtonFormField<String>(
                                    isExpanded: true,
                                    initialValue: _account,
                                    decoration: InputDecoration(
                                      labelText: context.tr('account'),
                                    ),
                                    items: [
                                      for (final pair in [
                                        ('all', 'visitorAll'),
                                        ('signed_in', 'visitorSignedIn'),
                                        ('anonymous', 'visitorAnonymous'),
                                      ])
                                        DropdownMenuItem(
                                          value: pair.$1,
                                          child: Text(context.tr(pair.$2)),
                                        ),
                                    ],
                                    onChanged: _loading
                                        ? null
                                        : (v) {
                                            _account = v!;
                                            _page = 1;
                                            _load();
                                          },
                                  ),
                                ),
                                SizedBox(
                                  width: 220,
                                  child: DropdownButtonFormField<String>(
                                    isExpanded: true,
                                    initialValue: _sort,
                                    decoration: InputDecoration(
                                      labelText: context.tr('visitorSort'),
                                    ),
                                    items: [
                                      for (final pair in [
                                        ('newest', 'visitorNewest'),
                                        ('oldest', 'visitorOldest'),
                                      ])
                                        DropdownMenuItem(
                                          value: pair.$1,
                                          child: Text(context.tr(pair.$2)),
                                        ),
                                    ],
                                    onChanged: _loading
                                        ? null
                                        : (v) {
                                            _sort = v!;
                                            _page = 1;
                                            _load();
                                          },
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 20),
                            _loading
                                ? const Center(
                                    child: CircularProgressIndicator(),
                                  )
                                : _failed
                                ? Center(
                                    child: TextButton(
                                      onPressed: _load,
                                      child: Text(context.tr('retry')),
                                    ),
                                  )
                                : _rows.isEmpty
                                ? Center(
                                    child: Text(
                                      context.tr('visitorEmpty'),
                                      textAlign: TextAlign.center,
                                    ),
                                  )
                                : SingleChildScrollView(
                                    child: SingleChildScrollView(
                                      scrollDirection: Axis.horizontal,
                                      child: DataTable(
                                        horizontalMargin: 8,
                                        columnSpacing: 24,
                                        dividerThickness: .3,
                                        columns: [
                                          for (final key in [
                                            'visitorIp',
                                            'visitorEntry',
                                            'visitorLastObserved',
                                            'visitorDeparture',
                                            'visitorDuration',
                                            'account',
                                            'visitorLocale',
                                          ])
                                            DataColumn(
                                              label: Text(context.tr(key)),
                                            ),
                                        ],
                                        rows: [
                                          for (final row in _rows)
                                            DataRow(
                                              cells: [
                                                DataCell(
                                                  SelectableText(
                                                    row['ip'] is String &&
                                                            (row['ip']
                                                                    as String)
                                                                .isNotEmpty
                                                        ? row['ip'] as String
                                                        : context.tr(
                                                            'visitorIpUnavailable',
                                                          ),
                                                  ),
                                                ),
                                                DataCell(
                                                  Text(
                                                    _time(
                                                      context,
                                                      row['entered_at'],
                                                    ),
                                                  ),
                                                ),
                                                DataCell(
                                                  Text(
                                                    _time(
                                                      context,
                                                      row['last_observed_at'],
                                                    ),
                                                  ),
                                                ),
                                                const DataCell(Text('—')),
                                                const DataCell(Text('—')),
                                                DataCell(
                                                  Text(
                                                    row['masked_email']
                                                            as String? ??
                                                        context.tr(
                                                          row['signed_in'] ==
                                                                  true
                                                              ? 'visitorSignedIn'
                                                              : 'visitorAnonymous',
                                                        ),
                                                  ),
                                                ),
                                                DataCell(
                                                  Text(
                                                    (row['locale'] as String?)
                                                                ?.isNotEmpty ==
                                                            true
                                                        ? '${row['locale']}'
                                                        : '—',
                                                  ),
                                                ),
                                              ],
                                            ),
                                        ],
                                      ),
                                    ),
                                  ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        IconButton(
                          constraints: const BoxConstraints.tightFor(
                            width: 48,
                            height: 48,
                          ),
                          tooltip: context.tr('visitorPrevious'),
                          onPressed: _page > 1 && !_loading
                              ? () {
                                  _page--;
                                  _load();
                                }
                              : null,
                          icon: const Icon(Icons.chevron_left),
                        ),
                        Expanded(
                          child: Text(
                            context.tr('visitorPage', {'page': '$_page'}),
                            textAlign: TextAlign.center,
                            maxLines: 2,
                          ),
                        ),
                        IconButton(
                          constraints: const BoxConstraints.tightFor(
                            width: 48,
                            height: 48,
                          ),
                          tooltip: context.tr('visitorNext'),
                          onPressed: _more && !_loading
                              ? () {
                                  _page++;
                                  _load();
                                }
                              : null,
                          icon: const Icon(Icons.chevron_right),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
