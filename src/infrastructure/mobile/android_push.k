// Android-only optional host. Keep credentials external, preserve the plain
// host build and never infer consent from the presence of a Firebase file.
namespace android_push;

import std;
import os;
import json;
import src.domain.mobile.manifest;

const RECENT_NOTIFICATIONS: i64 = 256;
const NOTIFICATION_ID_BYTES: i64 = 128;
const REGISTRATION_ID_BYTES: i64 = 24;
const DIRECT: i32 = 1;
const MENTION: i32 = 2;
const GROUP: i32 = 3;

// Generate the Android allowlist from the same rules for each preference.
fn allowed_audience(audience: i32, mention_only: bool) -> bool
    ensures personal: (audience != DIRECT && audience != MENTION) || result
    ensures ordinary_group: audience != GROUP || result == !mention_only
    ensures known: !result || audience == DIRECT || audience == MENTION || audience == GROUP
{
    return audience == DIRECT || audience == MENTION || (audience == GROUP && !mention_only);
}

fn append_audience(out: u8[>..]&, name: const u8[:], audience: i32) {
    if !allowed_audience(audience, false) { return; }
    out.append(str("        if (\"", name, "\".equals(audience)) return ")[..]);
    if allowed_audience(audience, true) {
        out.append("true;\n");
    } else {
        out.append("\"0\".equals(read(\"mention_only\",1));\n");
    }
}

// One ASCII scope digest and one separator per entry, plus a line ending.
fn receipt_bytes(entries: i64, id_bytes: i64) -> i64
    requires entries >= 1 && entries <= 256
    requires id_bytes >= 1 && id_bytes <= 128
    ensures exact: result == entries * (64 + 1 + id_bytes + 1)
    ensures bounded: result > 0 && result <= 49664
{
    return entries * (66 + id_bytes);
}

// The pinned messaging SDK requires API 23. The host compiles against the
// target SDK and uses the Android 13 notification permission (API 33).
fn compatible(min_sdk: i32, target_sdk: i32, notifications: bool, bytes: i64) -> bool
    ensures permission: !result || notifications
    ensures supported: !result || (min_sdk >= 23 && target_sdk >= 33)
    ensures bounded: !result || (bytes > 0 && bytes <= 1048576)
    ensures configured: !notifications || min_sdk < 23 || target_sdk < 33 || bytes <= 0 || bytes > 1048576 || result
{
    return notifications && min_sdk >= 23 && target_sdk >= 33 && bytes > 0 && bytes <= 1048576;
}

fn matches_application(raw: const u8[:], package_name: const u8[:]) -> bool {
    var nodes: json::Node[>..] = [];
    var decoded: u8[>..] = [];
    let root, error = json::parse(raw,nodes,decoded);
    if error.len > 0 || !root || package_name.len == 0 { return false; }
    let project = json::member(root,"project_info");
    let clients = json::member(root,"client");
    if !project || !clients || json::member(root,"private_key") { return false; }
    let number, valid = json::as_string(json::member(project,"project_number"));
    if !valid || number.len == 0 { return false; }
    var client = clients.first;
    while client {
        let info = json::member(client,"client_info");
        if info {
            let android = json::member(info,"android_client_info");
            if android {
                let name, named = json::as_string(json::member(android,"package_name"));
                let id, identified = json::as_string(json::member(info,"mobilesdk_app_id"));
                if named && name == package_name && identified && id.len > 0 { return true; }
            }
        }
        client .= client.next;
    }
    return false;
}

fn resolve(package_name: const u8[:], min_sdk: i32, target_sdk: i32, notifications: bool,
           config: u8[>..]&) -> bool {
    config.clear();
    var path: u8[>..] = [];
    if !env("KMOBILE_FCM_CONFIG",path) || path.len == 0 { return true; }
    var canonical: u8[>..] = [];
    if !realpath(path[..],canonical) || stat_kind(canonical[..],false) != 1 ||
       !compatible(min_sdk,target_sdk,notifications,stat_size(canonical[..],false)) { return false; }
    for c in canonical { if c < 32 { return false; } }
    var raw: u8[>..] = [];
    if !read_file(canonical[..],raw) || !matches_application(raw[..],package_name) { return false; }
    config.append(canonical[..]);
    return true;
}

fn append_manifest(out: u8[>..]&, pkg: const u8[:]) {
    out.append("    <meta-data android:name=\"firebase_messaging_auto_init_enabled\" android:value=\"false\" />\n");
    out.append("    <meta-data android:name=\"firebase_analytics_collection_enabled\" android:value=\"false\" />\n");
    out.append("    <meta-data android:name=\"firebase_messaging_notification_delegation_enabled\" android:value=\"false\" />\n");
    out.append("    <service android:name=\"");
    out.append(pkg);
    out.append(".KMobileActivity$PushService\" android:exported=\"false\">\n");
    out.append("      <intent-filter><action android:name=\"com.google.firebase.MESSAGING_EVENT\" /></intent-filter>\n");
    out.append("    </service>\n");
}

fn append_dependencies(out: u8[>..]&, config: const u8[:]) {
    var path: u8[>..] = [];
    mobile_manifest_ctx::escape_kotlin_string(config,path);
    // Pin the registration-token API expected by the native client.
    out.append("dependencies {\n");
    out.append("    implementation(\"com.google.firebase:firebase-messaging:25.0.1\")\n");
    out.append("    implementation(\"com.google.android.gms:play-services-base:18.7.2\")\n");
    out.append("}\n");
    // Keep the external file as an input. Do not copy its contents to a
    // generated project or select a stale variant's google-services.json.
    out.append("afterEvaluate {\n");
    out.append("    tasks.withType<com.google.gms.googleservices.GoogleServicesTask>().configureEach {\n");
    out.append("        googleServicesJsonFiles.set(listOf(file(\"");
    out.append(path[..]);
    out.append("\")))\n    }\n}\n");
}

// Plain and Firebase hosts share the same one-byte preference and the
// same immutable intent. No title, body or account data leaves the alert.
fn append_alert_policy(out: u8[>..]&) {
    out.append("final class KMobileAlert {\n");
    out.append("    static final int LEGACY = -1, BLOCKED = 0, SILENT = 1, SOUND = 2;\n");
    out.append("    static int mode(File root) {\n");
    out.append("        File file = new File(root,\"kmobile_push_alert\");\n");
    out.append("        if (!file.exists()) return LEGACY;\n");
    out.append("        try (java.io.FileInputStream stream = new java.io.FileInputStream(file)) {\n");
    out.append("            int value = stream.read() - '0';\n");
    out.append("            return value >= BLOCKED && value <= SOUND && stream.read() == -1 ? value : BLOCKED;\n");
    out.append("        } catch (java.io.IOException unreadable) { return BLOCKED; }\n");
    out.append("    }\n");
    out.append("    static String channel(String base, int mode) { return mode == SILENT ? base + \"_silent\" : base; }\n");
    out.append("}\n");
}

fn append_notification_builder(out: u8[>..]&) {
    out.append("    @SuppressWarnings(\"deprecation\")\n");
    out.append("    private static Notification.Builder notificationBuilder(Context context, NotificationManager manager,\n");
    out.append("                                                              String base, String label) {\n");
    out.append("        if (manager == null || (Build.VERSION.SDK_INT >= 24 && !manager.areNotificationsEnabled())) return null;\n");
    out.append("        if (Build.VERSION.SDK_INT >= 33 && context.checkSelfPermission(\"android.permission.POST_NOTIFICATIONS\")\n");
    out.append("                != PackageManager.PERMISSION_GRANTED) return null;\n");
    out.append("        int mode = KMobileAlert.mode(context.getFilesDir());\n");
    out.append("        if (mode == KMobileAlert.BLOCKED) return null;\n");
    out.append("        Notification.Builder builder;\n");
    out.append("        if (Build.VERSION.SDK_INT >= 26) {\n");
    out.append("            NotificationChannel original = manager.getNotificationChannel(base);\n");
    out.append("            if (original != null && original.getImportance() == NotificationManager.IMPORTANCE_NONE) return null;\n");
    out.append("            String key = KMobileAlert.channel(base,mode);\n");
    out.append("            boolean silent = mode == KMobileAlert.SILENT;\n");
    out.append("            String suffix = \"zh\".equals(java.util.Locale.getDefault().getLanguage()) ? \"（静音）\" : \" (silent)\";\n");
    out.append("            NotificationChannel channel = new NotificationChannel(key, silent ? label + suffix : label,\n");
    out.append("                    silent ? NotificationManager.IMPORTANCE_LOW : NotificationManager.IMPORTANCE_DEFAULT);\n");
    out.append("            if (silent) { channel.setSound(null,null); channel.enableVibration(false); }\n");
    out.append("            manager.createNotificationChannel(channel);\n");
    out.append("            builder = new Notification.Builder(context,key);\n");
    out.append("        } else {\n");
    out.append("            builder = new Notification.Builder(context);\n");
    out.append("            if (mode == KMobileAlert.SOUND) builder.setDefaults(Notification.DEFAULT_SOUND);\n");
    out.append("        }\n");
    out.append("        Intent open = new Intent(context,KMobileActivity.class)\n");
    out.append("                .addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP | Intent.FLAG_ACTIVITY_SINGLE_TOP);\n");
    out.append("        int flags = Build.VERSION.SDK_INT >= 23 ? android.app.PendingIntent.FLAG_IMMUTABLE : 0;\n");
    out.append("        android.app.PendingIntent tap = android.app.PendingIntent.getActivity(context,0,open,flags);\n");
    out.append("        return builder.setContentIntent(tap).setAutoCancel(true);\n");
    out.append("    }\n");
}

fn append_state(out: u8[>..]&) {
    out.append("// Files shared with the K sandbox. This code also runs in the offline JVM test.\n");
    out.append("final class KMobilePushState {\n");
    out.append(str("    static final int RECENT = ", RECENT_NOTIFICATIONS, ", MAX_ID = ", NOTIFICATION_ID_BYTES,
                   ", MAX_HISTORY = ", receipt_bytes(RECENT_NOTIFICATIONS, NOTIFICATION_ID_BYTES),
                   ", REGISTRATION_BYTES = ", REGISTRATION_ID_BYTES, ";\n")[..]);
    out.append("    static final String PREFIX = \"kmobile_push_\";\n");
    out.append("    private final File root;\n");
    out.append("    KMobilePushState(File root) { this.root = root; }\n");
    out.append("    File file(String name) {\n");
    out.append("        return new File(root, PREFIX + name);\n");
    out.append("    }\n");
    out.append("    boolean enabled(String name) {\n");
    out.append("        try (java.io.FileInputStream in = new java.io.FileInputStream(file(name))) {\n");
    out.append("            return in.read() == '1' && in.read() == -1;\n");
    out.append("        } catch (java.io.IOException failure) { return false; }\n");
    out.append("    }\n");
    out.append("    boolean store(String name, String value) {\n");
    out.append("        File temp = null;\n");
    out.append("        try {\n");
    out.append("            temp = File.createTempFile(\".kmobile-push-\", \".tmp\", root);\n");
    out.append("            try (FileOutputStream out = new FileOutputStream(temp)) {\n");
    out.append("                out.write(value.getBytes(StandardCharsets.US_ASCII));\n");
    out.append("                out.getFD().sync();\n");
    out.append("            }\n");
    out.append("            return temp.renameTo(file(name));\n");
    out.append("        } catch (java.io.IOException failure) {\n");
    out.append("            return false;\n");
    out.append("        } finally {\n");
    out.append("            if (temp != null) temp.delete();\n");
    out.append("        }\n");
    out.append("    }\n");
    out.append("    private static boolean ascii(String value, int max) {\n");
    out.append("        if (value == null || value.isEmpty() || value.length() > max) return false;\n");
    out.append("        for (int i=0; i<value.length(); ++i)\n");
    out.append("            if (value.charAt(i)<33 || value.charAt(i)>126) return false;\n");
    out.append("        return true;\n");
    out.append("    }\n");
    out.append("    private boolean clearBinding() {\n");
    out.append("        boolean blocked = store(\"bound\",\"0\") || file(\"bound\").delete();\n");
    out.append("        boolean cleared = store(\"registration\",\"\") || file(\"registration\").delete();\n");
    out.append("        return blocked && cleared;\n");
    out.append("    }\n");
    out.append("    // Invalidate the previous registration before exposing a new token to the K loop.\n");
    out.append("    boolean prepareToken(String token) {\n");
    out.append("        synchronized (KMobilePushState.class) {\n");
    out.append("            if (ascii(token,4096) && token.equals(read(\"token\",4096))) return true;\n");
    out.append("            boolean cleared = clearBinding();\n");
    out.append("            file(\"token\").delete();\n");
    out.append("            return cleared;\n");
    out.append("        }\n");
    out.append("    }\n");
    out.append("    boolean allowRegistration(boolean services, boolean notifications) {\n");
    out.append("        synchronized (KMobilePushState.class) {\n");
    out.append("            if (services && notifications && enabled(\"consent\")) return true;\n");
    out.append("            prepareToken(null);\n");
    out.append("            store(\"status\",services ? \"denied\" : \"unavailable\");\n");
    out.append("            return false;\n");
    out.append("        }\n");
    out.append("    }\n");
    out.append("    void pending() {\n");
    out.append("        if (!file(\"token\").isFile()) store(\"status\",\"pending\");\n");
    out.append("    }\n");
    out.append("    boolean publish(boolean services, boolean notifications, String token) {\n");
    out.append("        synchronized (KMobilePushState.class) {\n");
    out.append("            if (!allowRegistration(services,notifications)) return false;\n");
    out.append("            if (ascii(token,4096) && prepareToken(token) && store(\"token\",token) &&\n");
    out.append("                enabled(\"consent\") && store(\"status\",\"ready\")) return true;\n");
    out.append("            prepareToken(null);\n");
    out.append("            store(\"status\",enabled(\"consent\") ? \"error\" : \"denied\");\n");
    out.append("            return false;\n");
    out.append("        }\n");
    out.append("    }\n");
    out.append("    private boolean acceptsAudience(String audience) {\n");
    append_audience(out, "direct", DIRECT);
    append_audience(out, "mention", MENTION);
    append_audience(out, "group", GROUP);
    out.append("        return false;\n");
    out.append("    }\n");
    out.append("    boolean canNotify(boolean granted, String kind, String id, String registration, String audience) {\n");
    out.append("        return granted && \"message\".equals(kind) && ascii(id,MAX_ID) && registration != null &&\n");
    out.append("               registration.length() == REGISTRATION_BYTES && registration.matches(\"[0-9A-Za-z]+\") &&\n");
    out.append("               acceptsAudience(audience) && KMobileAlert.mode(root) != KMobileAlert.BLOCKED &&\n");
    out.append("               enabled(\"consent\") && enabled(\"bound\") && registration.equals(read(\"registration\",REGISTRATION_BYTES));\n");
    out.append("    }\n");
    out.append("    private String read(String name, int limit) {\n");
    out.append("        File input = file(name);\n");
    out.append("        if (!input.exists()) return \"\";\n");
    out.append("        long length = input.length();\n");
    out.append("        if (length < 0 || length > limit) return null;\n");
    out.append("        try (java.io.DataInputStream in = new java.io.DataInputStream(new java.io.FileInputStream(input))) {\n");
    out.append("            byte[] raw = new byte[(int)length];\n");
    out.append("            in.readFully(raw);\n");
    out.append("            if (in.read() != -1) return null;\n");
    out.append("            return new String(raw,StandardCharsets.US_ASCII);\n");
    out.append("        } catch (java.io.IOException error) { return null; }\n");
    out.append("    }\n");
    out.append("    String owner() { return read(\"owner\",64); }\n");
    out.append("    // Android's setOnlyAlertOnce lasts only as long as the active notification.\n");
    out.append("    // Reserve the ID before posting. Keep the bounded history across restarts,\n");
    out.append("    // without storing a device token, sender, recipient name or message body.\n");
    out.append("    interface Permission { boolean granted(); }\n");
    out.append("    boolean deliver(String scope, String id, String registration, String audience, Permission permission, Runnable post) {\n");
    out.append("        synchronized (KMobilePushState.class) {\n");
    out.append("            if (scope == null || !scope.matches(\"[0-9a-fA-F]{64}\") || !scope.equals(owner()) ||\n");
    out.append("                !canNotify(true,\"message\",id,registration,audience)) return false;\n");
    out.append("            String history = read(\"receipts\",MAX_HISTORY);\n");
    out.append("            if (history == null) return false;\n");
    out.append("            String key = scope + \":\" + id;\n");
    out.append("            String[] records = history.split(\"\\n\");\n");
    out.append("            StringBuilder next = new StringBuilder(key);\n");
    out.append("            int kept = 1;\n");
    out.append("            for (String record : records) {\n");
    out.append("                if (key.equals(record)) return false;\n");
    out.append("                if (kept < RECENT && ascii(record,65 + MAX_ID)) {\n");
    out.append("                    next.append('\\n').append(record);\n");
    out.append("                    ++kept;\n");
    out.append("                }\n");
    out.append("            }\n");
    out.append("            if (!store(\"receipts\",next.toString())) return false;\n");
    out.append("            boolean posted = false;\n");
    out.append("            try {\n");
    out.append("                if (!permission.granted() || !scope.equals(owner()) ||\n");
    out.append("                    !canNotify(true,\"message\",id,registration,audience)) return false;\n");
    out.append("                post.run();\n");
    out.append("                posted = true;\n");
    out.append("                return true;\n");
    out.append("            } finally {\n");
    out.append("                if (!posted) store(\"receipts\",history);\n");
    out.append("            }\n");
    out.append("        }\n");
    out.append("    }\n");
    out.append("}\n");
}

fn append_service(out: u8[>..]&) {
    out.append("    // Only the K client can grant consent or enable a binding. No network\n");
    out.append("    // request is allowed until the user and the OS both permit notifications.\n");
    out.append("    public static final class PushService extends com.google.firebase.messaging.FirebaseMessagingService {\n");
    out.append("        private static final String CHANNEL = \"kmobile_messages\";\n");
    out.append("        private static final java.util.concurrent.ScheduledExecutorService SERIAL =\n");
    out.append("                java.util.concurrent.Executors.newSingleThreadScheduledExecutor();\n");
    out.append("        private static android.os.FileObserver observer;\n");
    out.append("        private static long generation;\n");
    out.append("        private static boolean requesting;\n");
    out.append("        private static boolean removing;\n");
    out.append("        private static int retrySeconds = 5;\n");
    out.append("\n");
    out.append("        private static KMobilePushState state(Context context) {\n");
    out.append("            return new KMobilePushState(context.getFilesDir());\n");
    out.append("        }\n");
    out.append("        private static boolean supported(Context context) {\n");
    out.append("            try {\n");
    out.append("                return com.google.android.gms.common.GoogleApiAvailability.getInstance()\n");
    out.append("                        .isGooglePlayServicesAvailable(context) == com.google.android.gms.common.ConnectionResult.SUCCESS;\n");
    out.append("            } catch (RuntimeException unavailable) { return false; }\n");
    out.append("        }\n");
    out.append("        private static boolean permitted(Context context) {\n");
    out.append("            if (Build.VERSION.SDK_INT >= 33 && context.checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS)\n");
    out.append("                    != PackageManager.PERMISSION_GRANTED) return false;\n");
    out.append("            NotificationManager manager = context.getSystemService(NotificationManager.class);\n");
    out.append("            if (manager == null || (Build.VERSION.SDK_INT >= 24 && !manager.areNotificationsEnabled())) return false;\n");
    out.append("            if (Build.VERSION.SDK_INT >= 26) {\n");
    out.append("                NotificationChannel channel = manager.getNotificationChannel(CHANNEL);\n");
    out.append("                if (channel != null && channel.getImportance() == NotificationManager.IMPORTANCE_NONE) return false;\n");
    out.append("            }\n");
    out.append("            return true;\n");
    out.append("        }\n");
    out.append("\n");
    out.append("        @SuppressWarnings(\"deprecation\")\n");
    out.append("        static synchronized void install(Context context) {\n");
    out.append("            Context app = context.getApplicationContext();\n");
    out.append("            if (observer == null) {\n");
    out.append("                observer = new android.os.FileObserver(app.getFilesDir().getAbsolutePath(),\n");
    out.append("                        android.os.FileObserver.CLOSE_WRITE | android.os.FileObserver.MOVED_TO |\n");
    out.append("                        android.os.FileObserver.MOVED_FROM | android.os.FileObserver.DELETE) {\n");
    out.append("                    @Override public void onEvent(int event, String path) {\n");
    out.append("                        if ((KMobilePushState.PREFIX+\"consent\").equals(path)) refresh(app);\n");
    out.append("                    }\n");
    out.append("                };\n");
    out.append("                observer.startWatching();\n");
    out.append("            }\n");
    out.append("            state(app).store(\"available\",\"1\");\n");
    out.append("        }\n");
    out.append("        static void refresh(Context context) {\n");
    out.append("            Context app = context.getApplicationContext();\n");
    out.append("            SERIAL.execute(() -> reconcile(app));\n");
    out.append("        }\n");
    out.append("        private static boolean allowed(Context app) {\n");
    out.append("            return allowed(app,false);\n");
    out.append("        }\n");
    out.append("        private static boolean allowed(Context app, boolean incomingToken) {\n");
    out.append("            boolean services = supported(app);\n");
    out.append("            KMobilePushState state = state(app);\n");
    out.append("            boolean registered = incomingToken || state.file(\"token\").exists() || requesting;\n");
    out.append("            if (state.allowRegistration(services,permitted(app))) return true;\n");
    out.append("            ++generation;\n");
    out.append("            requesting = false;\n");
    out.append("            retrySeconds = 5;\n");
    out.append("            if (registered && services && !removing) {\n");
    out.append("                removing = true;\n");
    out.append("                try {\n");
    out.append("                    com.google.firebase.messaging.FirebaseMessaging.getInstance().deleteToken()\n");
    out.append("                            .addOnCompleteListener(SERIAL, task -> {\n");
    out.append("                                removing = false;\n");
    out.append("                                if (permitted(app)) reconcile(app);\n");
    out.append("                            });\n");
    out.append("                } catch (RuntimeException failure) { removing = false; }\n");
    out.append("            }\n");
    out.append("            return false;\n");
    out.append("        }\n");
    out.append("        private static void reconcile(Context app) {\n");
    out.append("            if (!allowed(app) || requesting || removing) return;\n");
    out.append("            long request = ++generation;\n");
    out.append("            requesting = true;\n");
    out.append("            // Refreshing a live token must not tear down the existing binding.\n");
    out.append("            state(app).pending();\n");
    out.append("            SERIAL.schedule(() -> {\n");
    out.append("                if (request != generation || !requesting) return;\n");
    out.append("                ++generation;\n");
    out.append("                requesting = false;\n");
    out.append("                publish(app,null);\n");
    out.append("            },45,java.util.concurrent.TimeUnit.SECONDS);\n");
    out.append("            try {\n");
    out.append("                com.google.firebase.messaging.FirebaseMessaging.getInstance().getToken()\n");
    out.append("                        .addOnCompleteListener(SERIAL, task -> {\n");
    out.append("                            if (request != generation) return;\n");
    out.append("                            requesting = false;\n");
    out.append("                            publish(app, task.isSuccessful() ? task.getResult() : null);\n");
    out.append("                        });\n");
    out.append("            } catch (RuntimeException failure) {\n");
    out.append("                requesting = false;\n");
    out.append("                publish(app,null);\n");
    out.append("            }\n");
    out.append("        }\n");
    out.append("        private static void publish(Context app, String token) {\n");
    out.append("            if (!allowed(app)) return;\n");
    out.append("            if (!state(app).publish(supported(app),permitted(app),token)) {\n");
    out.append("                long failed = generation;\n");
    out.append("                SERIAL.schedule(() -> {\n");
    out.append("                    if (failed == generation) reconcile(app);\n");
    out.append("                },retrySeconds,java.util.concurrent.TimeUnit.SECONDS);\n");
    out.append("                retrySeconds = Math.min(300,retrySeconds*2);\n");
    out.append("            } else {\n");
    out.append("                retrySeconds = 5;\n");
    out.append("            }\n");
    out.append("        }\n");
    out.append("        @Override public void onNewToken(String token) {\n");
    out.append("            Context app = getApplicationContext();\n");
    out.append("            state(app).prepareToken(token);\n");
    out.append("            SERIAL.execute(() -> {\n");
    out.append("                if (!allowed(app,true) || removing) return;\n");
    out.append("                ++generation;\n");
    out.append("                requesting = false;\n");
    out.append("                publish(app,token);\n");
    out.append("            });\n");
    out.append("        }\n");
    out.append("        @Override public void onMessageReceived(com.google.firebase.messaging.RemoteMessage message) {\n");
    out.append("            if (message.getNotification() != null) return;\n");
    out.append("            java.util.Map<String,String> data = message.getData();\n");
    out.append("            String id = data.get(\"notificationId\");\n");
    out.append("            String registration = data.get(\"registrationId\"), audience = data.get(\"audience\");\n");
    out.append("            KMobilePushState delivery = state(this);\n");
    out.append("            String scope = delivery.owner();\n");
    out.append("            if (!delivery.canNotify(permitted(this),data.get(\"kind\"),id,registration,audience)) return;\n");
    out.append("            boolean zh = \"zh\".equals(java.util.Locale.getDefault().getLanguage());\n");
    out.append("            String title = getApplicationInfo().loadLabel(getPackageManager()).toString();\n");
    out.append("            NotificationManager manager = getSystemService(NotificationManager.class);\n");
    out.append("            Notification.Builder builder = notificationBuilder(this,manager,CHANNEL,zh ? \"消息\" : \"Messages\");\n");
    out.append("            if (builder == null) return;\n");
    out.append("            Notification notification = builder.setSmallIcon(android.R.drawable.ic_dialog_email)\n");
    out.append("                    .setContentTitle(title).setContentText(zh ? \"收到新消息\" : \"New message\")\n");
    out.append("                    .setOnlyAlertOnce(true)\n");
    out.append("                    .setVisibility(Notification.VISIBILITY_PRIVATE).build();\n");
    out.append("            try { delivery.deliver(scope,id,registration,audience,() -> permitted(this),() -> manager.notify(id,1,notification)); }\n");
    out.append("            catch (SecurityException denied) { refresh(this); }\n");
    out.append("        }\n");
    out.append("    }\n");
}
