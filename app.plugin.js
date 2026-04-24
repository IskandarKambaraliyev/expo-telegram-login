const { withInfoPlist, withAndroidManifest } = require('@expo/config-plugins');

/**
 * @param {import('@expo/config-plugins').ExpoConfig} config
 * @param {{ callbackScheme?: string }} options
 */
const withTelegramLogin = (config, options = {}) => {
  const callbackScheme = options.callbackScheme ?? config.scheme;

  // iOS: allow UIApplication.canOpenURL("tg://") for crossapp detection
  config = withInfoPlist(config, (c) => {
    const existing = c.modResults.LSApplicationQueriesSchemes || [];
    if (!existing.includes('tg')) {
      c.modResults.LSApplicationQueriesSchemes = [...existing, 'tg'];
    }
    return c;
  });

  // iOS: register the callback URL scheme (CFBundleURLTypes) if provided
  if (callbackScheme) {
    config = withInfoPlist(config, (c) => {
      const urlTypes = c.modResults.CFBundleURLTypes || [];
      const alreadyRegistered = urlTypes.some(
        (entry) =>
          Array.isArray(entry.CFBundleURLSchemes) &&
          entry.CFBundleURLSchemes.includes(callbackScheme)
      );
      if (!alreadyRegistered) {
        c.modResults.CFBundleURLTypes = [
          ...urlTypes,
          {
            CFBundleURLName: `${c.modResults.CFBundleIdentifier}.tglogin`,
            CFBundleURLSchemes: [callbackScheme],
          },
        ];
      }
      return c;
    });
  }

  // Android: add intent-filter for the callback deep link
  if (callbackScheme) {
    config = withAndroidManifest(config, (c) => {
      const app = c.modResults.manifest.application?.[0];
      if (!app) return c;

      const activities = app.activity || [];
      const mainActivity = activities.find(
        (a) => a.$?.['android:name'] === '.MainActivity'
      ) ?? activities[0];

      if (!mainActivity) return c;

      const intentFilters = mainActivity['intent-filter'] || [];
      const alreadyRegistered = intentFilters.some((f) =>
        (f.data || []).some(
          (d) => d.$?.['android:scheme'] === callbackScheme && d.$?.['android:host'] === 'tglogin'
        )
      );

      if (!alreadyRegistered) {
        intentFilters.push({
          action: [{ $: { 'android:name': 'android.intent.action.VIEW' } }],
          category: [
            { $: { 'android:name': 'android.intent.category.DEFAULT' } },
            { $: { 'android:name': 'android.intent.category.BROWSABLE' } },
          ],
          data: [
            {
              $: {
                'android:scheme': callbackScheme,
                'android:host': 'tglogin',
              },
            },
          ],
        });
        mainActivity['intent-filter'] = intentFilters;
      }

      return c;
    });
  }

  return config;
};

module.exports = withTelegramLogin;
