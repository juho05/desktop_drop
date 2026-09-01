# desktop_drop fork

A plugin which allows user dragging files to your flutter desktop applications.

|         |            |
|---------|------------|
| Windows | ✅          |
| Linux   | ✅          |
| macOS   | ✅          |
| iOS     | ✅          |
| iPadOS  | ✅          |
| Android | ✅(preview) |
| Web     | ✅          |

## Getting Started

1. Add `desktop_drop` to your `pubspec.yaml`.

```yaml
  desktop_drop: $latest_version
```

2. Then you can use `DropTarget` to receive file drop events.

```dart
class ExampleDragTarget extends StatefulWidget {
  const ExampleDragTarget({Key? key}) : super(key: key);

  @override
  _ExampleDragTargetState createState() => _ExampleDragTargetState();
}

class _ExampleDragTargetState extends State<ExampleDragTarget> {
  final List<XFile> _list = [];

  bool _dragging = false;

  @override
  Widget build(BuildContext context) {
    return DropTarget(
      onDragDone: (detail) {
        setState(() {
          _list.addAll(detail.files);
        });
      },
      onDragEntered: (detail) {
        setState(() {
          _dragging = true;
        });
      },
      onDragExited: (detail) {
        setState(() {
          _dragging = false;
        });
      },
      child: Container(
        height: 200,
        width: 200,
        color: _dragging ? Colors.blue.withOpacity(0.4) : Colors.black26,
        child: _list.isEmpty
            ? const Center(child: Text("Drop here"))
            : Text(_list.join("\n")),
      ),
    );
  }
}

```

## iOS / iPadOS

Drag and drop works out of the box — no entitlement or `Info.plist` change is
required. Items dragged from other apps (Files, Photos, Mail, …) are delivered
by the system as copies: the plugin materializes each item into a per-drop
folder inside the app's temporary directory and reports that path, with
`DropItem.fromPromise` set to `true` and no `extraAppleBookmark`. Copy anything
you want to keep out of that folder, since the system reclaims the temporary
directory.

On iPad, dropping from another app requires that app to be in Split View, Slide
Over or Stage Manager. On iPhone, dragging between apps is available from
iOS 15 onwards; dragging within your own app works everywhere.

## LICENSE

see LICENSE file
