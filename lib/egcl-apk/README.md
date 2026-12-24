# Android applications with ASDF

Run `asdf:make` on a secondary system such as `android-egl/apk` to build a
signed NativeActivity APK. The host can be EGCL or SBCL on Linux. The
builder uses Common Lisp and Ironclad. Android SDK tools are optional
for independent verification.

## Build the example

Use the external Evergreen API 4 NativeActivity runtime. Its directory
contains `runtime.json`, `templates/android.lisp` and a native library
per target. The [example](../../examples/android-egl/android-egl.asd)
specifies runtime version 0.0.11 and arm64-v8a. The Android CLI archive
built by this repository lacks those libraries.

From the repository root, install the pinned dependencies once. Set
`EGCL_APK_RUNTIME` if the runtime is outside `/usr/libexec/egcl/android/`.

```sh
(cd lib/egcl-apk && ocicl install)
export CL_SOURCE_REGISTRY="(:source-registry (:tree \"$PWD/lib/egcl-apk/\") :ignore-inherited-configuration)"
egcl --no-init --eval '(asdf:load-asd (truename "examples/android-egl/android-egl.asd"))' \
     --eval '(asdf:make "android-egl/apk")'
```

The default output is `examples/android-egl/build/android-egl.apk`.
Each project reuses its own unencrypted development signing identity in
`.egcl-apk-key`. Keep it private and out of source control.

## Define your own APK

Keep host-loadable code in the primary system. The secondary system
lists the assets in a flat directory. The runtime loads `app.lisp` on
startup. It can load other files from the asset index.

```lisp
(asdf:defsystem "my-app" :components ())
(asdf:defsystem "my-app/apk"
  :defsystem-depends-on ("egcl-apk-asdf")
  :class "egcl-apk-asdf:android-apk"
  :build-operation "egcl-apk-asdf:apk-op"
  :version "1.0"
  :apk-package "org.example.myapp"
  :apk-label "My App"
  :apk-hosts ("aarch64-linux-android" "x86_64-linux-android")
  :components ((:static-file "app.lisp")))
```

See the [system definition](asdf-integration.lisp) for the optional
permissions, SDK levels, version code, runtime requirements and output
paths. The builder supports APK v2 signing, a native activity and flat
assets. For the SDK-based generator see [Android packaging](../../packaging/android/README.md).

## Test

After installing the dependencies, use a private scratch directory. These
tests use a synthetic runtime and need no Android device. The final step
requires Android SDK Build Tools.

```sh
export EGCL_APK_TEST_DIR=$(mktemp -d)
egcl --no-init --load lib/egcl-apk/tests/run.lisp
python3 lib/egcl-apk/tests/verify.py "$EGCL_APK_TEST_DIR" "$ANDROID_HOME/build-tools/34.0.0"
```
