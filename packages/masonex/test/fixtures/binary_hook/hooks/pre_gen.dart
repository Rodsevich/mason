import 'dart:typed_data';

import 'package:masonex/masonex.dart';

void run(HookContext context) {
  // Emit a binary value. It must survive the hook->masonex bridge as bytes
  // (not be degraded to a JSON int array / stringifiable List<dynamic>).
  context.vars = <String, dynamic>{
    ...context.vars,
    'bin': Uint8List.fromList(<int>[0x89, 0x50, 0x4E, 0x47, 1, 2, 3, 255, 254]),
  };
}
