use std::env;
use std::fs;
use std::io;
use std::path::{Path, PathBuf};
use std::process::Command;

fn check_zig_version() {
    let out = Command::new("zig")
        .arg("version")
        .output()
        .expect("`zig` not found in PATH (revo-sys needs zig 0.17 to build liberevo)");
    let version = String::from_utf8_lossy(&out.stdout);
    let mut nums = version
        .trim()
        .split(|c: char| !c.is_ascii_digit())
        .filter(|s| !s.is_empty())
        .filter_map(|s| s.parse::<u64>().ok());
    let (major, minor) = (nums.next().unwrap_or(0), nums.next().unwrap_or(0));
    if (major, minor) < (0, 17) {
        panic!("revo-sys needs zig >= 0.17, found `{}`", version.trim());
    }
}

fn copy_dir(src: &Path, dst: &Path) -> io::Result<()> {
    fs::create_dir_all(dst)?;
    for entry in fs::read_dir(src)? {
        let entry = entry?;
        let to = dst.join(entry.file_name());
        if entry.file_type()?.is_dir() {
            copy_dir(&entry.path(), &to)?;
        } else {
            fs::copy(entry.path(), to)?;
        }
    }
    Ok(())
}

fn main() {
    check_zig_version();

    let manifest_dir = PathBuf::from(env::var("CARGO_MANIFEST_DIR").unwrap());
    let out_dir = PathBuf::from(env::var("OUT_DIR").unwrap());

    let vendor = manifest_dir.join("vendor");
    let vendored = vendor.join("build.zig").exists();
    let src_root = if vendored {
        vendor
    } else {
        manifest_dir
            .ancestors()
            .nth(3)
            .expect("crate has to be <repo>/extra/rust/revo-sys or carry vendor/")
            .to_path_buf()
    };
    let zig_root = if vendored {
        let dst = out_dir.join("zig-src");
        copy_dir(&src_root, &dst).expect("couldn't copy vendor/ to OUT_DIR");
        dst
    } else {
        src_root.clone()
    };

    let prefix = out_dir.join("zig-out");
    let lib_dir = prefix.join("lib");
    let header = prefix.join("include/revo/revo.h");

    let status = Command::new("zig")
        // cant use any external deps
        .args(["build", "lib", "-Dfeatures="])
        .arg("--prefix")
        .arg(&prefix)
        .arg("--cache-dir")
        .arg(out_dir.join("zig-cache"))
        .current_dir(&zig_root)
        .status()
        .expect("Failed to run `zig build lib`");

    if !status.success() {
        panic!("`zig build lib` failed");
    }

    let bindings = bindgen::Builder::default()
        // The input header we would like to generate
        // bindings for.
        .header(header.to_string_lossy())
        // Tell cargo to invalidate the built crate whenever any of the
        // included header files changed.
        .parse_callbacks(Box::new(bindgen::CargoCallbacks::new()))
        .raw_line("unsafe impl Sync for RevoBinding {}")
        .raw_line("unsafe impl Send for RevoBinding {}")
        .allowlist_item(".?(?i-u:revo).*")
        .generate()
        .expect("Unable to generate bindings");

    // Write the bindings to the $OUT_DIR/bindings.rs file.
    bindings
        .write_to_file(out_dir.join("bindings.rs"))
        .expect("Couldn't write bindings!");

    // Link the static library built by `zig build lib`.
    println!("cargo:rustc-link-search=native={}", lib_dir.display());
    println!("cargo:rustc-link-lib=static=erevo");
    // libm is linked separately by the Zig build for C consumers
    // (see `src/capi/tests.c` link line); Rust doesn't link it automatically on Linux.
    if !cfg!(target_os = "macos") && !cfg!(target_env = "msvc") {
        println!("cargo:rustc-link-lib=m");
    }

    println!("cargo:rerun-if-changed=build.rs");
    println!("cargo:rerun-if-changed={}", src_root.join("src").display());
}
