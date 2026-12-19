import 'metrics.dart';

// A browser tab shares processes and GPU memory. Do not assign process
// counters to a page or report unsupported measurements as zero.
Usage readUsage(int ticks) => const Usage();
