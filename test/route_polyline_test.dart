// وظيفة الملف: يتحقق من فك الخط المرمّز الذي يعيده /api/maps/route (مثال Google المرجعي) كما يستعمله drawRoute.
import 'package:flutter_test/flutter_test.dart';
import 'package:siro_map/src/utils/polyline_utils.dart';

void main() {
  test('decodes the Google reference polyline', () {
    final pts = PolylineUtils.decode('_p~iF~ps|U_ulLnnqC_mqNvxq`@');
    expect(pts.length, 3);
    expect(pts[0].latitude, closeTo(38.5, 1e-6));
    expect(pts[0].longitude, closeTo(-120.2, 1e-6));
    expect(pts[2].latitude, closeTo(43.252, 1e-6));
    expect(pts[2].longitude, closeTo(-126.453, 1e-6));
  });
}
