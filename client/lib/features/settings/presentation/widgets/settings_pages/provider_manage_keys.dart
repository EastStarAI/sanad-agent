import 'package:flutter/widgets.dart';

/// Stable widget keys owned by the provider manage page and its tests.
class ProviderManageKeys {
  ProviderManageKeys._();

  static const Key page = Key('provider_manage_page');
  static const Key loading = Key('provider_manage_loading');
  static const Key loadError = Key('provider_manage_error');
  static const Key retry = Key('provider_manage_retry');
  static const Key back = Key('provider_manage_back');
  static const Key rename = Key('provider_manage_rename');
  static const Key renameField = Key('provider_manage_rename_field');
  static const Key renameSave = Key('provider_manage_rename_save');
  static const Key connectionCard = Key('provider_manage_connection');
  static const Key status = Key('provider_manage_status');
  static const Key statusDetail = Key('provider_manage_status_detail');
  static const Key keyButton = Key('provider_manage_key_button');
  static const Key reconnect = Key('provider_manage_reconnect');
  static const Key address = Key('provider_manage_address');
  static const Key addressEdit = Key('provider_manage_address_edit');
  static const Key protocol = Key('provider_manage_protocol');
  static const Key failureNote = Key('provider_manage_failure_note');
  static const Key chatSwitch = Key('provider_manage_chat_switch');
  static const Key chatState = Key('provider_manage_chat_state');
  static const Key defaultModel = Key('provider_manage_default_model');
  static const Key failoverSwitch = Key('provider_manage_failover_switch');
  static const Key saveError = Key('provider_manage_save_error');
  static const Key testButton = Key('provider_manage_test');
  static const Key testResult = Key('provider_manage_test_result');
  static const Key testFailure = Key('provider_manage_test_failure');
  static const Key testError = Key('provider_manage_test_error');
  static const Key deleteButton = Key('provider_manage_delete');
  static const Key deleteConfirm = Key('provider_manage_delete_confirm');
  static const Key keyField = Key('provider_manage_key_field');
  static const Key keySave = Key('provider_manage_key_save');
  static const Key keyRemove = Key('provider_manage_key_remove');
  static const Key keyRemoveConfirm = Key('provider_manage_key_remove_confirm');
  static const Key addressField = Key('provider_manage_address_field');
  static const Key addressSave = Key('provider_manage_address_save');
  static const Key addressSaveWithoutKey = Key(
    'provider_manage_address_save_without_key',
  );
  static const Key addressKeyQuestion = Key(
    'provider_manage_address_key_question',
  );
  static const Key addressKeyField = Key('provider_manage_address_key_field');
  static const Key chatUnassigned = Key('provider_manage_chat_unassigned');
  static const Key chatConfirm = Key('provider_manage_chat_confirm');
  static Key chatReplacement(String id) =>
      Key('provider_manage_chat_replacement_$id');
}
