# Generate a Common Lisp Android app

To build an APK from an ASDF system definition, see [egcl-apk-asdf](../../lib/egcl-apk/README.md).

For the SDK generator, point ANDROID_HOME at your Android SDK.
Install a JDK and the Evergreen `egcl-target-android` API 4 package.
If installed elsewhere, set EGCL_ANDROID_RUNTIME to its directory.
Run the generator with a new output directory.

```sh
packaging/android/egcl-android-new build/demo --package org.example.demo --name "EGCL Demo"
make -C build/demo verify HOSTS="aarch64-linux-android x86_64-linux-android"
```

This builds and signs a debug APK for arm64-v8a and x86_64. The default
host alone is aarch64-linux-android. Edit `assets/app.lisp` in the
generated project. The EGL example clears the screen in a loop and
changes the color when touched. Use `--template minimal` for a lifecycle
example without OpenGL. The generated README covers SDK installation,
device selection, assets, launch and release signing.

The generator, Lisp templates and SDK builder are adapted from Evergreen
c0926876. The APK packages Lisp source and loads it on Android with the
external NativeActivity runtime. This is a separate target from the new
Linux EGCL compiler. No desktop executable or desktop FASL runs on Android.
The builder checks the target API, runtime version, ELF architecture,
segment alignment and SHA-256 before packaging.

Run `python3 -B -m unittest discover packaging/android` for generator and
builder tests. For a device check, use `make install`, `make run` and
`make logcat` in the generated project with SERIAL set to the test device.
Look for "EGL ready" followed by "Touch received" after tapping the view.
