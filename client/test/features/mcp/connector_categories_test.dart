import 'package:flutter_test/flutter_test.dart';

import 'package:sanad_client/features/mcp/domain/models/connector_catalog_models.dart';
import 'package:sanad_client/features/mcp/presentation/widgets/connector_categories.dart';
import 'package:sanad_client/features/mcp/presentation/widgets/connector_list_item.dart';

ConnectorListItem _catalogItem(String id, String category) =>
    ConnectorListItem(
      key: id,
      id: id,
      name: id,
      description: '',
      source: ConnectorSource.catalog,
      connectionState: ConnectorConnectionState.notConnected,
      installed: false,
      enabled: true,
      category: category,
    );

ConnectorListItem _customItem(String id) => ConnectorListItem(
  key: id,
  id: id,
  name: id,
  description: '',
  source: ConnectorSource.custom,
  connectionState: ConnectorConnectionState.connected,
  installed: true,
  enabled: true,
);

void main() {
  group('connector categories', () {
    test('keeps first-appearance order and puts custom servers last', () {
      final groups = groupConnectorItems([
        _catalogItem('linear', 'project_management'),
        _customItem('my-server'),
        _catalogItem('gmail', 'mail_calendar'),
        _catalogItem('jira', 'project_management'),
      ]);

      expect(
        [for (final group in groups) group.token],
        ['project_management', 'mail_calendar', connectorCustomCategoryToken],
      );
      expect(groups.first.items.map((item) => item.id), ['linear', 'jira']);
      expect(groups.last.items.single.id, 'my-server');
    });

    test('filters to one category and keeps unknown tokens distinct', () {
      final items = [
        _catalogItem('mystery', 'future_category'),
        _catalogItem('gmail', 'mail_calendar'),
      ];

      expect(connectorCategoryTokens(items), [
        'future_category',
        'mail_calendar',
      ]);
      expect(
        groupConnectorItems(items, category: 'mail_calendar').single.items.single.id,
        'gmail',
      );
    });

    test('an entry without a category lands in the generic section', () {
      final groups = groupConnectorItems([_catalogItem('plain', '  ')]);

      expect(groups.single.token, connectorOtherCategoryToken);
    });
  });
}
