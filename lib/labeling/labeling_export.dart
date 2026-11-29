/// Build the export artifacts for a labeling session:
///   <session_id>.session.json   — session header + time-sync/reboot logs
///   <session_id>.labels.jsonl   — one surviving label per line
/// Pure Dart string builders (unit-testable); the UI writes them to temp files and
/// hands them to the system share sheet (share_plus). See docs/LABELS_SCHEMA.md.
library;

import 'dart:convert';

import 'labeling_session.dart';

class ExportFiles {
  const ExportFiles(this.sessionJsonName, this.sessionJson, this.labelsName, this.labelsJsonl);
  final String sessionJsonName;
  final String sessionJson;
  final String labelsName;
  final String labelsJsonl;
}

/// Surviving labels only, sorted by start time; open intervals are closed at the
/// session end (or their start if no end) so an export never has a dangling open.
ExportFiles buildExport(LabelingSession s) {
  final List<LabelEvent> labels = <LabelEvent>[...s.labels]
    ..sort((LabelEvent a, LabelEvent b) => a.phoneUtcMs.compareTo(b.phoneUtcMs));
  final StringBuffer jl = StringBuffer();
  for (final LabelEvent e in labels) {
    final Map<String, Object?> row = e.toExportJson();
    if (e.isInterval && e.endPhoneUtcMs == null) {
      row['end_phone_utc_ms'] = s.endedUtcMs ?? e.phoneUtcMs; // close dangling interval
    }
    jl.writeln(jsonEncode(row));
  }
  return ExportFiles(
    '${s.sessionId}.session.json',
    const JsonEncoder.withIndent(' ').convert(s.toSessionJson()),
    '${s.sessionId}.labels.jsonl',
    jl.toString(),
  );
}
