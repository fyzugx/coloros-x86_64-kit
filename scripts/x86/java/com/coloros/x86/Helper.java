package com.coloros.x86;

import java.lang.reflect.InvocationTargetException;
import java.lang.reflect.Method;

/**
 * ColorOS on AOSP x86_64: system_server 用の補助 (libcolorosx86.so が PathClassLoader で読み込んで install() を呼ぶ)。
 *
 * ColorOS の system_server には OPPO 独自のサービスが数百あり、その多くは OPPO 独自の HAL やネイティブの
 * サービス (x86_64 には無い) を前提にしている。それらのスレッドで例外が出ると、既定の処理
 * (RuntimeInit.KillApplicationHandler) が system_server ごと終わらせ、端末全体が再起動を繰り返す。
 * ここでは main 以外のスレッドの例外をログに残して握りつぶし、そのスレッドの Looper を回し続ける
 * (そのスレッドの残りのメッセージはそのまま処理される)。main スレッドの例外は従来どおり。
 *
 * Android の API はリフレクションで呼ぶ (android.jar なしでコンパイルするため)。
 */
public final class Helper implements Thread.UncaughtExceptionHandler {
    private static final String TAG = "colorosx86";
    private static final int MAX_SWALLOW = 5000;
    private static int sSwallowed;
    private final Thread.UncaughtExceptionHandler mOriginal;

    private Helper(Thread.UncaughtExceptionHandler original) {
        mOriginal = original;
    }

    /** system_server の起動の早い段階で呼ばれる */
    public static void install() {
        Thread.UncaughtExceptionHandler current = Thread.getDefaultUncaughtExceptionHandler();
        if (current instanceof Helper) {
            return;
        }
        Thread.setDefaultUncaughtExceptionHandler(new Helper(current));
        log(4, "system_server: exceptions on non-main threads are logged and their loopers keep running");
        allowTranslatedAbisForMultiArch();
    }

    /**
     * Android 16 のパッケージマネージャーは、multiArch のアプリ (Google Play 開発者サービス・Chrome・Google アプリなど。
     * arm64 と 32 ビット arm のライブラリを持つ) の ABI を「ネイティブに動く ABI」だけから選ぶ
     * (フラグ force_multi_arch_native_libs_match、read-only で有効)。ro.dalvik.vm.isa.&lt;isa&gt; がある ABI は
     * 翻訳とみなされて外れるため、この端末では arm64-v8a が候補にならず、ABI が null になる
     * (ネイティブライブラリが読めず、Google Play 開発者サービスが落ち続ける)。
     * ARM 翻訳層 (libndk_translation) で arm64 が動くので、端末の ABI 一覧 (x86_64, arm64-v8a) をそのまま
     * 「ネイティブに動く ABI」として使わせる。x86_64 のライブラリがあるアプリは今までどおり x86_64 が優先される。
     * 結果は PackageAbiHelperImpl の静的な変数に覚えられるので、パッケージの走査より前にそこへ入れておく。
     */
    private static void allowTranslatedAbisForMultiArch() {
        try {
            ClassLoader cl = Thread.currentThread().getContextClassLoader();
            Class<?> helper = Class.forName("com.android.server.pm.PackageAbiHelperImpl", false, cl);
            Class<?> build = Class.forName("android.os.Build");
            String[] abis64 = (String[]) build.getField("SUPPORTED_64_BIT_ABIS").get(null);
            String[] abis32 = (String[]) build.getField("SUPPORTED_32_BIT_ABIS").get(null);
            java.lang.reflect.Field f64 = helper.getDeclaredField("sNativelySupported64BitAbis");
            java.lang.reflect.Field f32 = helper.getDeclaredField("sNativelySupported32BitAbis");
            f64.setAccessible(true);
            f32.setAccessible(true);
            f64.set(null, abis64.clone());
            f32.set(null, abis32.clone());
            log(4, "system_server: multiArch apps may use translated ABIs " + java.util.Arrays.toString(abis64));
        } catch (Throwable t) {
            log(5, "system_server: could not adjust natively supported ABIs: " + t);
        }
    }

    @Override
    public void uncaughtException(Thread t, Throwable e) {
        if (mOriginal == null || "main".equals(t.getName()) || sSwallowed >= MAX_SWALLOW) {
            if (mOriginal != null) {
                mOriginal.uncaughtException(t, e);
            }
            return;
        }
        sSwallowed++;
        log(5, "swallowed exception #" + sSwallowed + " on thread '" + t.getName() + "' (system_server keeps running)\n"
                + stackTrace(e));
        keepLooping(t);
    }

    /** そのスレッドに Looper があれば、もう一度回す (このハンドラから戻るとスレッドが終わるため) */
    private void keepLooping(Thread t) {
        try {
            Class<?> looper = Class.forName("android.os.Looper");
            Object me = looper.getMethod("myLooper").invoke(null);
            if (me == null) {
                return;
            }
            looper.getMethod("loop").invoke(null);
        } catch (InvocationTargetException ite) {
            Throwable cause = ite.getCause() != null ? ite.getCause() : ite;
            uncaughtException(t, cause);
        } catch (Throwable ignored) {
            // Looper を回せない場合はスレッドが終わるだけ
        }
    }

    private static String stackTrace(Throwable e) {
        try {
            Method m = Class.forName("android.util.Log").getMethod("getStackTraceString", Throwable.class);
            return (String) m.invoke(null, e);
        } catch (Throwable ignored) {
            return String.valueOf(e);
        }
    }

    private static void log(int priority, String msg) {
        try {
            Method m = Class.forName("android.util.Log").getMethod("println", int.class, String.class, String.class);
            m.invoke(null, priority, TAG, msg);
        } catch (Throwable ignored) {
            System.err.println(TAG + ": " + msg);
        }
    }
}
