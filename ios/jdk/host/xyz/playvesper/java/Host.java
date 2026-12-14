package xyz.playvesper.java;

import java.io.*;
import java.lang.reflect.*;
import java.net.*;
import java.nio.charset.StandardCharsets;
import java.nio.file.*;
import java.util.*;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.jar.JarFile;
import java.util.stream.Stream;

/**
 * Runs, inside the app, the Java programs horizon-prepare starts as processes on a computer: iOS starts no processes,
 * and a process creates one JVM only. Each program gets its own class loader and thread group, as a process would
 * have its own JVM; they run one at a time (the app runs the preparation one step at a time), so System.out is theirs
 * while they run. They share the JVM's working directory: the preparer names their files by full path.
 *
 * <p>Vanilla's bootstrap costs a minute or more without a JIT, so programs on the same classes share it (unless
 * VESPER_JAVA_SHARE=0): a bootstrapped worker's loader stays after the preparer ends the worker, for the next worker
 * on the same classes and classpath, the one-off exporters on them, and the data generator (in the server side's).
 */
public final class Host {
    /** Java threads' stacks: Zero interprets on the native stack, and vanilla's codecs recurse deeply. */
    private static final long STACK = 256L << 20;
    private static final AtomicInteger NEXT = new AtomicInteger();
    private static final Map<Integer, Worker> WORKERS = new HashMap<>();
    private static final boolean SHARE = !"0".equals(System.getenv("VESPER_JAVA_SHARE"));
    /** Bootstrapped loaders kept for reuse, by classes and classpath. */
    private static final Map<String, Worker> KEPT = new HashMap<>();
    private static final PrintStream OUT = System.out, ERR = System.err;
    /** Set when a program called System.exit: this JVM can't run another (its shutdown has begun). */
    private static volatile Integer exited;

    static {
        // System.exit runs the shutdown hooks before it halts: this one never ends, so the JVM never halts and the
        // app lives on. The thread that called exit waits forever; the program it ran counts as ended with its code.
        Runtime.getRuntime().addShutdownHook(new Thread(() -> {
            synchronized (Host.class) {
                if (exited == null) exited = -1;
                Host.class.notifyAll();
            }
            for (;;) {
                try {
                    Thread.sleep(Long.MAX_VALUE);
                } catch (InterruptedException ignored) {
                }
            }
        }, "vesper-exit"));
    }

    private Host() {}

    /** Whether a program called System.exit, after which nothing more can run until Vesper starts again. */
    public static boolean usedUp() {
        return exited != null;
    }

    // ---- one program: `java [options] -cp <path> <main> args...` or `java [options] -jar <jar> args...` ----

    /** Runs the program `argv` names (java's own arguments), with its output in `log`; returns its exit code. */
    public static int run(String[] argv, String log) throws Exception {
        if (usedUp()) throw new IllegalStateException("Java stopped after an earlier step; open Vesper again");
        String classpath = null, jar = null, main = null;
        int i = 0;
        for (; i < argv.length; i++) {
            String a = argv[i];
            if (a.equals("-cp") || a.equals("-classpath") || a.equals("--class-path")) {
                classpath = argv[++i];
            } else if (a.equals("-jar")) {
                jar = argv[++i];
                i++;
                break;
            } else if (a.startsWith("-D")) {
                int eq = a.indexOf('=');
                if (eq > 2) System.setProperty(a.substring(2, eq), a.substring(eq + 1));
                else System.setProperty(a.substring(2), "");
            } else if (a.startsWith("-")) {
                // -Xmx, -XX:..., -Xverify: this JVM's own settings hold for every program
            } else {
                main = a;
                i++;
                break;
            }
        }
        String[] args = Arrays.copyOfRange(argv, Math.min(i, argv.length), argv.length);
        if (jar != null) {
            try (var file = new JarFile(jar)) {
                main = file.getManifest().getMainAttributes().getValue("Main-Class");
            }
            // Vanilla's server bundle unpacks its libraries into the working directory: the JVM's, the same for
            // every program
            classpath = jar;
        }
        if (main == null) throw new IllegalArgumentException("No main class in " + String.join(" ", argv));
        // A one-off exporter on classes a kept worker has bootstrapped: one more task there
        if (SHARE && classpath != null && main.startsWith("dev.horizonlab.parity.")) {
            int cut = classpath.indexOf(File.pathSeparatorChar);
            Worker kept;
            synchronized (WORKERS) {
                kept = cut < 0 ? null : KEPT.get(classpath.substring(0, cut) + "\n" + classpath.substring(cut + 1));
            }
            if (kept != null) {
                String error = task(kept, log, main, args);
                return error.isEmpty() ? 0 : usedUp() ? exited : 1;
            }
        }
        // The data generator, in a server-side worker already bootstrapped: the same game on the same classes
        if (jar != null && "net.minecraft.data.Main".equals(System.getProperty("bundlerMainClass"))) {
            Worker server = serverWorker();
            if (server != null) {
                System.clearProperty("bundlerMainClass");
                String error = task(server, log, "net.minecraft.data.Main", args);
                return error.isEmpty() ? 0 : usedUp() ? exited : 1;
            }
        }
        var loader = new Loader(paths(classpath));
        var group = new Group("program-" + NEXT.incrementAndGet());
        String name = main;
        try (var out = open(log)) {
            System.setOut(out);
            System.setErr(out);
            try {
                var thread = new Thread(group, () -> {
                    try {
                        Class.forName(name, true, loader).getMethod("main", String[].class).invoke(null, (Object) args);
                    } catch (InvocationTargetException e) {
                        sneaky(e.getCause());
                    } catch (ReflectiveOperationException e) {
                        sneaky(e);
                    }
                }, "main", STACK);
                thread.setContextClassLoader(loader);
                thread.start();
                // As a process: it ends with its last thread that isn't a daemon
                synchronized (Host.class) {
                    while (exited == null && group.running()) Host.class.wait(200);
                }
                if (exited != null) return exited;
                return group.failed ? 1 : 0;
            } finally {
                out.flush();
                System.setOut(OUT);
                System.setErr(ERR);
                unload(loader);
            }
        }
    }

    // ---- an exporter worker: PrepareWorker's loop (dev.horizonlab.parity), driven by calls instead of lines ----

    private static final class Worker {
        final Loader loader;
        final String key;
        final List<Runnable> resets = new ArrayList<>();

        Worker(Loader loader, String key) {
            this.loader = loader;
            this.key = key;
        }
    }

    /** A bootstrapped worker on the server side's classes (the exporters' "server" folder), if any. */
    private static Worker serverWorker() {
        if (!SHARE) return null;
        synchronized (WORKERS) {
            for (var w : KEPT.values()) {
                if (Path.of(w.key.substring(0, w.key.indexOf('\n'))).getFileName().toString().equals("server")) return w;
            }
        }
        return null;
    }

    /** Starts a worker on `classes` and `classpath`: vanilla bootstrapped once, as PrepareWorker does. */
    public static int workerStart(String classes, String classpath, String log) throws Exception {
        if (usedUp()) throw new IllegalStateException("Java stopped after an earlier step; open Vesper again");
        String shareKey = classes + "\n" + classpath;
        if (SHARE) {
            synchronized (WORKERS) {
                var w = KEPT.get(shareKey);
                if (w != null) {
                    int id = NEXT.incrementAndGet();
                    WORKERS.put(id, w);
                    return id;
                }
            }
        }
        var paths = new ArrayList<URL>();
        paths.add(Path.of(classes).toUri().toURL());
        paths.addAll(Arrays.asList(paths(classpath)));
        var worker = new Worker(new Loader(paths.toArray(URL[]::new)), shareKey);
        String error = onThread(worker.loader, log, () -> {
            var L = worker.loader;
            Class.forName("net.minecraft.SharedConstants", true, L).getMethod("tryDetectVersion").invoke(null);
            Class.forName("net.minecraft.server.Bootstrap", true, L).getMethod("bootStrap").invoke(null);
            var registry = Class.forName("net.minecraft.core.Registry", false, L);
            var named = Class.forName("net.minecraft.core.HolderSet$Named", false, L);
            var result = Class.forName("net.minecraft.tags.TagLoader$LoadResult", false, L);
            Method getTags = registry.getMethod("getTags"), key = registry.getMethod("key");
            Method tagKey = named.getMethod("key"), tagStream = named.getMethod("stream");
            Method prepare = registry.getMethod("prepareTagReload", result);
            Method apply = prepare.getReturnType().getMethod("apply");
            Constructor<?> make = result.getConstructors()[0];
            var all = (Iterable<?>) Class.forName("net.minecraft.core.registries.BuiltInRegistries", true, L)
                .getField("REGISTRY").get(null);
            for (Object r : all) {
                var tags = new HashMap<Object, List<?>>();
                try (var stream = (Stream<?>) getTags.invoke(r)) {
                    for (var it = stream.iterator(); it.hasNext();) {
                        Object tag = it.next();
                        tags.put(tagKey.invoke(tag), ((Stream<?>) tagStream.invoke(tag)).toList());
                    }
                }
                Object k = key.invoke(r);
                worker.resets.add(() -> {
                    try {
                        apply.invoke(prepare.invoke(r, make.newInstance(k, tags)));
                    } catch (ReflectiveOperationException e) {
                        sneaky(e);
                    }
                });
            }
            System.setProperty("horizon.prepare.reuse", "true");
            return null;
        });
        if (!error.isEmpty()) {
            unload(worker.loader);
            throw new IllegalStateException("The exporter JVM didn't start: " + error);
        }
        int id = NEXT.incrementAndGet();
        synchronized (WORKERS) {
            WORKERS.put(id, worker);
            if (SHARE) KEPT.put(shareKey, worker);
        }
        return id;
    }

    /** One exporter's main on worker `id`; "" when it worked, else the error, as PrepareWorker replies. */
    public static String workerTask(int id, String log, String main, String[] args) throws Exception {
        if (usedUp()) return "Java stopped after an earlier step; open Vesper again";
        Worker worker;
        synchronized (WORKERS) {
            worker = WORKERS.get(id);
        }
        if (worker == null) return "No such exporter JVM";
        return task(worker, log, "dev.horizonlab.parity." + main, args);
    }

    /** `main` on `worker`, then its tags as they were after the bootstrap. */
    private static String task(Worker worker, String log, String main, String[] args) throws Exception {
        return onThread(worker.loader, log, () -> {
            try {
                Class.forName(main, true, worker.loader).getMethod("main", String[].class).invoke(null, (Object) args);
            } finally {
                for (var reset : worker.resets) reset.run();
            }
            return null;
        });
    }

    public static void workerEnd(int id) {
        Worker worker;
        synchronized (WORKERS) {
            worker = WORKERS.remove(id);
            if (worker == null || KEPT.containsValue(worker)) return;
        }
        unload(worker.loader);
    }

    // ---- shared ----

    private interface Work {
        Object call() throws Exception;
    }

    /** `work` on a thread of its own (a big stack, the worker's loader), its output appended to `log`. */
    private static String onThread(Loader loader, String log, Work work) throws Exception {
        String[] error = {""};
        try (var out = open(log)) {
            System.setOut(out);
            System.setErr(out);
            try {
                var thread = new Thread(null, () -> {
                    try {
                        work.call();
                    } catch (Throwable t) {
                        Throwable cause = t instanceof InvocationTargetException ? t.getCause() : t;
                        cause.printStackTrace(out);
                        error[0] = cause.toString();
                    }
                }, "vesper-exporter", STACK);
                thread.setContextClassLoader(loader);
                thread.start();
                synchronized (Host.class) {
                    while (exited == null && thread.isAlive()) Host.class.wait(200);
                }
                if (exited != null) return "The exporter called System.exit(" + exited + ")";
            } finally {
                out.flush();
                System.setOut(OUT);
                System.setErr(ERR);
            }
        }
        return error[0];
    }

    private static PrintStream open(String log) throws IOException {
        return new PrintStream(new FileOutputStream(log, true), true, StandardCharsets.UTF_8);
    }

    private static URL[] paths(String classpath) throws MalformedURLException {
        if (classpath == null) return new URL[0];
        var urls = new ArrayList<URL>();
        for (String p : classpath.split(File.pathSeparator)) {
            if (!p.isEmpty()) urls.add(Path.of(p).toUri().toURL());
        }
        return urls.toArray(URL[]::new);
    }

    /** Lets a program's classes go: vanilla's executors and log4j hold its loader until they stop. */
    private static void unload(Loader loader) {
        var thread = Thread.currentThread();
        var before = thread.getContextClassLoader();
        thread.setContextClassLoader(loader);
        try {
            for (String[] stop : new String[][] {
                {"net.minecraft.util.Util", "shutdownExecutors"},
                {"org.apache.logging.log4j.LogManager", "shutdown"},
            }) {
                if (loader.loaded(stop[0])) {
                    try {
                        Class.forName(stop[0], false, loader).getMethod(stop[1]).invoke(null);
                    } catch (Throwable ignored) {
                    }
                }
            }
            loader.close();
        } catch (IOException ignored) {
        } finally {
            thread.setContextClassLoader(before);
        }
        System.gc();
    }

    private static final class Loader extends URLClassLoader {
        Loader(URL[] urls) {
            super(urls, ClassLoader.getPlatformClassLoader());
        }

        boolean loaded(String name) {
            return findLoadedClass(name) != null;
        }
    }

    private static final class Group extends ThreadGroup {
        volatile boolean failed;

        Group(String name) {
            super(name);
        }

        @Override
        public void uncaughtException(Thread t, Throwable e) {
            failed = true;
            e.printStackTrace();
        }

        boolean running() {
            var threads = new Thread[activeCount() + 8];
            int n = enumerate(threads, true);
            for (int i = 0; i < n; i++) {
                if (threads[i].isAlive() && !threads[i].isDaemon()) return true;
            }
            return false;
        }
    }

    @SuppressWarnings("unchecked")
    private static <T extends Throwable> void sneaky(Throwable t) throws T {
        throw (T) t;
    }
}
