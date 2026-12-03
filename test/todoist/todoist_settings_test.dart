import 'package:flutter_test/flutter_test.dart';
import 'package:hue_memory/settings/secret_store.dart';
import 'package:hue_memory/todoist/todoist_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('persists Todoist token in secret store, never plaintext prefs', () async {
    SharedPreferences.setMockInitialValues({});
    final secrets = MemorySecretStore();
    final store = PrefsTodoistSettingsStore(secrets: secrets);

    await store.write(const TodoistSettings(apiToken: 'todoist-test-token'));

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(PrefsTodoistSettingsStore.keyApiToken), isNull);
    expect(
      await secrets.read(PrefsTodoistSettingsStore.keyApiToken),
      'todoist-test-token',
    );

    final read = await store.read();
    expect(read.hasToken, isTrue);
    expect(read.apiToken, 'todoist-test-token');
  });

  test('trims token on save and on load (including stored and legacy values)',
      () async {
    SharedPreferences.setMockInitialValues({});
    final secrets = MemorySecretStore({
      PrefsTodoistSettingsStore.keyApiToken: '  stored-token\n',
    });
    final store = PrefsTodoistSettingsStore(secrets: secrets);

    // Untrimmed value already in secure storage is trimmed on load.
    final loaded = await store.read();
    expect(loaded.apiToken, 'stored-token');

    // Whitespace / newline on save is trimmed before writing.
    await store.write(const TodoistSettings(apiToken: '\n  fresh-token \r\n'));
    expect(
      await secrets.read(PrefsTodoistSettingsStore.keyApiToken),
      'fresh-token',
    );
    expect((await store.read()).apiToken, 'fresh-token');

    // Legacy SharedPreferences migration also trims before migrating.
    SharedPreferences.setMockInitialValues({
      PrefsTodoistSettingsStore.keyApiToken: '  legacy-token\n',
    });
    final legacySecrets = MemorySecretStore();
    final legacyStore = PrefsTodoistSettingsStore(secrets: legacySecrets);
    final migrated = await legacyStore.read();
    expect(migrated.apiToken, 'legacy-token');
    expect(
      await legacySecrets.read(PrefsTodoistSettingsStore.keyApiToken),
      'legacy-token',
    );
  });
}
