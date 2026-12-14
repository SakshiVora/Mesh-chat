import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_mesh_network_example/features/mesh_chat/application/mesh_distances.dart';
import 'package:flutter_mesh_network_example/features/mesh_chat/presentation/widgets/mesh_peers_sheet.dart';

import 'package:flutter_mesh_network_example/main.dart';

void main() {
  testWidgets('example app builds with mesh idle', (WidgetTester tester) async {
    await tester.pumpWidget(const ExampleApp());

    expect(find.byType(ExampleApp), findsOneWidget);
    expect(find.text('No messages yet'), findsOneWidget);
    final connectionTile = find.ancestor(
      of: find.byIcon(Icons.bluetooth),
      matching: find.byType(ListTile),
    );
    final tile = tester.widget<ListTile>(connectionTile);
    final material = find.byWidgetPredicate(
      (widget) => widget is Material && identical(widget.child, tile),
    );
    expect(material, findsOneWidget);
    expect(
      tester
          .widget<IconButton>(
            find.widgetWithIcon(IconButton, Icons.arrow_upward_rounded),
          )
          .onPressed,
      isNull,
    );

    await tester.tap(find.byTooltip('Conversations'));
    await tester.pumpAndSettle();
    expect(find.text('Conversations'), findsOneWidget);
    expect(find.text('Mesh Chat'), findsWidgets);
  });

  testWidgets('the mesh peer sheet separates devices from distances', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(360, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MeshPeersSheet(
            peers: const [],
            localId: 'local',
            distances: MeshDistances(),
            onShareLocation: () {},
            sharingLocation: false,
          ),
        ),
      ),
    );
    expect(find.text('No devices heard recently.'), findsOneWidget);
    await tester.tap(find.text('Distances'));
    await tester.pumpAndSettle();
    expect(find.text('Share my location'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
