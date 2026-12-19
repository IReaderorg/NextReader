import 'dart:io';

import 'metrics.dart';

/// Test harness only. Read process counters outside measured frame work.
/// Never log proc contents, names, paths, PIDs, or platform errors.
Usage readUsage(int ticks) {
  int? rss, peak, cpu;
  try {
    rss = ProcessInfo.currentRss;
    peak = ProcessInfo.maxRss;
  } on Object {
    // A runtime may lack one or both memory counters.
  }
  if (Platform.isAndroid && ticks > 0) {
    try {
      final raw = File('/proc/self/stat').readAsStringSync();
      cpu = processCpuUs(raw, ticks);
    } on Object {
      // Restricted proc access is an unavailable sample.
    }
  }
  return Usage(
    rss: rss != null && rss > 0 ? rss : null,
    peak: peak != null && peak > 0 ? peak : null,
    cpu: cpu,
  );
}
