import 'package:flutter_test/flutter_test.dart';
import 'package:hyperusb_ui/features/cam/models/uvc_configuration.dart';

void main() {
  test('the fixed USB 2.0 UVC profile declares only MJPEG 720p30', () {
    const configuration = UvcConfiguration(
      format: 'mjpeg',
      width: 1280,
      height: 720,
      fps: 30,
    );

    expect(configuration.toJson(), {
      'enabled': true,
      'formats': [
        {
          'format': 'mjpeg',
          'frames': [
            {
              'width': 1280,
              'height': 720,
              'fps': [30],
            },
          ],
        },
      ],
    });
  });
}
