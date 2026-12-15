import argparse
import concurrent.futures
import os
import pathlib
import platform
import re
import shlex
import subprocess
import sys
import tempfile

from setuptools import Extension, find_packages, setup
from setuptools.command.build_ext import build_ext
from setuptools.errors import CompileError, LinkError

FFMPEG_LIBRARIES = [
    "avformat",
    "avcodec",
    "avdevice",
    "avutil",
    "avfilter",
    "swscale",
    "swresample",
]

# From 3.15 on, the modules are not compiled by Cython but from the C that
# NimToCy writes for the free-threaded stable ABI, abi3t (PEP 803), which
# Cython does not target: one binary that every CPython from 3.15 on loads,
# with the GIL or without.
abi3t = sys.implementation.name == "cpython" and sys.version_info >= (3, 15)

if abi3t:
    py_limited_api = True
    options = {"bdist_wheel": {"py_limited_api": "cp315"}}
    define_macros = [("Py_TARGET_ABI3T", "0x030F0000")]
elif sys.implementation.name == "cpython" and (3, 14) > sys.version_info >= (3, 12):
    py_limited_api = True
    options = {"bdist_wheel": {"py_limited_api": "cp312"}}
    define_macros = [("Py_LIMITED_API", 0x030C0000)]
else:
    py_limited_api = False
    options = {}
    define_macros = []


def get_config_from_directory(ffmpeg_dir):
    """
    Get distutils-compatible extension arguments for a specific directory.
    """
    if not os.path.isdir(ffmpeg_dir):
        print("The specified ffmpeg directory does not exist")
        exit(1)

    include_dir = os.path.join(FFMPEG_DIR, "include")
    library_dir = os.path.join(FFMPEG_DIR, "lib")
    if not os.path.exists(include_dir):
        include_dir = FFMPEG_DIR
    if not os.path.exists(library_dir):
        library_dir = FFMPEG_DIR

    return {
        "include_dirs": [include_dir],
        "libraries": FFMPEG_LIBRARIES,
        "library_dirs": [library_dir],
    }


def get_config_from_pkg_config():
    """
    Get distutils-compatible extension arguments using pkg-config.
    """
    pkg_config = os.environ.get("PKG_CONFIG", "pkg-config")
    try:
        raw_cflags = subprocess.check_output(
            [pkg_config, "--cflags", "--libs"]
            + ["lib" + name for name in FFMPEG_LIBRARIES]
        )
    except FileNotFoundError:
        print(f"{pkg_config} is required for building PyAV")
        exit(1)
    except subprocess.CalledProcessError:
        print(f"{pkg_config} could not find libraries {FFMPEG_LIBRARIES}")
        exit(1)

    known, unknown = parse_cflags(raw_cflags.decode("utf-8"))
    if unknown:
        print(f"pkg-config returned flags we don't understand: {unknown}")
        if "-pthread" in unknown:
            print("Building PyAV against static FFmpeg libraries is not supported.")
        exit(1)

    return known


def parse_cflags(raw_flags):
    parser = argparse.ArgumentParser(add_help=False)
    parser.add_argument("-I", dest="include_dirs", action="append")
    parser.add_argument("-L", dest="library_dirs", action="append")
    parser.add_argument("-l", dest="libraries", action="append")
    parser.add_argument("-D", dest="define_macros", action="append")
    parser.add_argument("-R", dest="runtime_library_dirs", action="append")

    raw_args = shlex.split(raw_flags.strip())
    args, unknown = parser.parse_known_args(raw_args)
    config = {k: v or [] for k, v in args.__dict__.items()}
    for i, x in enumerate(config["define_macros"]):
        parts = x.split("=", 1)
        value = x[1] or None if len(x) == 2 else None
        config["define_macros"][i] = (parts[0], value)
    return config, " ".join(shlex.quote(x) for x in unknown)


# Parse command-line arguments.
FFMPEG_DIR = None
for i, arg in enumerate(sys.argv):
    if arg.startswith("--ffmpeg-dir="):
        FFMPEG_DIR = arg.split("=")[1]
        del sys.argv[i]

# Locate ffmpeg libraries and headers.
if FFMPEG_DIR is not None:
    extension_extra = get_config_from_directory(FFMPEG_DIR)
elif platform.system() != "Windows":
    extension_extra = get_config_from_pkg_config()
else:
    extension_extra = {
        "include_dirs": [],
        "libraries": FFMPEG_LIBRARIES,
        "library_dirs": [],
    }

IMPORT_NAME = "av"
# The sources, generated from the .nim ones by scripts/nimtocy.sh:
# GENERATED_DIR/av/**/*.py + .pxd for Cython, the .c of each for abi3t, and
# GENERATED_DIR/include/*.pxd.
GENERATED_DIR = "generated"
SHARED_MODULE_NAME = f"{IMPORT_NAME}._cyutil"
BUNDLE_NAME = f"{IMPORT_NAME}._bundle"

compiler_directives = {
    "c_string_type": "str",
    "c_string_encoding": "utf8",
    "embedsignature": True,
    "binding": False,
    "language_level": 3,
    "freethreading_compatible": True,
    "emit_code_comments": False,
    # Otherwise every cdef class gets a __reduce_cython__ and a
    # __setstate_cython__, which for all but a few only raise the TypeError
    # that pickle raises without them. A class that pickles asks for them.
    "auto_pickle": False,
}


def make_extension(name, sources, extra_include_dirs=()):
    return Extension(
        name,
        sources=sources,
        include_dirs=[*extra_include_dirs, *extension_extra["include_dirs"]],
        libraries=extension_extra["libraries"],
        library_dirs=extension_extra["library_dirs"],
        define_macros=define_macros,
        py_limited_api=py_limited_api,
    )


def generated_modules(suffix):
    """(module name, path) of each generated file of the package with `suffix`."""
    if not os.path.isdir(os.path.join(GENERATED_DIR, IMPORT_NAME)):
        print(f"{GENERATED_DIR}/ is missing: run scripts/nimtocy.sh (or `make nim`)")
        exit(1)

    for dirname, dirnames, filenames in os.walk(
        os.path.join(GENERATED_DIR, IMPORT_NAME)
    ):
        for filename in filenames:
            base, ext = os.path.splitext(filename)
            if ext != suffix:
                continue
            path = os.path.join(dirname, filename)
            # Windows accepts / and \ alike, and os.sep is \ there.
            rel = os.path.relpath(os.path.join(dirname, base), GENERATED_DIR)
            yield rel.replace("/", ".").replace(os.sep, "."), path


def cython_modules():
    """The modules, cythonized from the generated .py files."""
    from Cython.Build import cythonize
    from Cython.Compiler.AutoDocTransforms import EmbedSignature

    # Monkey-patch Cython to not overwrite embedded signatures.
    old_embed_signature = EmbedSignature._embed_signature

    def new_embed_signature(self, sig, doc):
        # Strip any `self` parameters from the front.
        sig = re.sub(r"\(self(,\s+)?", "(", sig)

        # If they both start with the same signature; skip it.
        if sig and doc:
            new_name = sig.split("(")[0].strip()
            old_name = doc.split("(")[0].strip()
            if new_name == old_name:
                return doc
            if new_name.endswith("." + old_name):
                return doc

        return old_embed_signature(self, sig, doc)

    EmbedSignature._embed_signature = new_embed_signature

    extensions = [
        Extension(
            SHARED_MODULE_NAME,
            sources=[],
            define_macros=define_macros,
            py_limited_api=py_limited_api,
        ),
    ]
    for mod_name, path in generated_modules(".py"):
        extensions.append(make_extension(mod_name, [path]))

    # Cythonize in one pass so that the shared module can be generated alongside
    # the modules that import from it.
    return cythonize(
        extensions,
        compiler_directives=compiler_directives,
        build_dir="src",
        include_path=[os.path.join(GENERATED_DIR, "include"), GENERATED_DIR],
        shared_utility_qualified_name=SHARED_MODULE_NAME,
    )


def abi3t_modules():
    """The modules, from the C that NimToCy wrote for abi3t."""
    return [make_extension(name, [path]) for name, path in generated_modules(".c")]


ext_modules = abi3t_modules() if abi3t else cython_modules()


# Every compiled module is linked into one binary, av._bundle, instead of one
# shared library each: a module costs tens of kilobytes of its own however
# little it holds, so the single binary is about half the size. Each is still
# its own Python module. av/__init__.py installs the finder that asks the
# bundle for them by name, so imports, `__module__` and cimports are unchanged.
# A module Cython wrote is found by its PyInit_ function; one for abi3t, by its
# PyModExport_ function (PEP 793), which gives the slots to make it from.
BUNDLE_SOURCE = """\
/* Generated by setup.py; do not edit. */
#include <Python.h>
#include <string.h>

#ifdef Py_TARGET_ABI3T
typedef PySlot *bundle_init;
#else
typedef PyObject *bundle_init;
#endif

%(prototypes)s

static const struct {
    const char *name;
    bundle_init (*init)(void);
} bundled[] = {
%(entries)s
    {NULL, NULL},
};

static PyObject *bundle_names(PyObject *self, PyObject *unused) {
    Py_ssize_t count = 0;
    while (bundled[count].name) count++;
    PyObject *names = PyTuple_New(count);
    if (!names) return NULL;
    for (Py_ssize_t i = 0; i < count; i++) {
        PyObject *name = PyUnicode_FromString(bundled[i].name);
        if (!name) {
            Py_DECREF(names);
            return NULL;
        }
        PyTuple_SetItem(names, i, name);
    }
    return names;
}

/* create(spec): the module `spec` names, not yet executed. */
static PyObject *bundle_create(PyObject *self, PyObject *spec) {
    PyObject *name = PyObject_GetAttrString(spec, "name");
    if (!name) return NULL;
    const char *wanted = PyUnicode_AsUTF8AndSize(name, NULL);
    if (!wanted) {
        Py_DECREF(name);
        return NULL;
    }
    for (int i = 0; bundled[i].name; i++) {
        if (strcmp(bundled[i].name, wanted) != 0) continue;
        Py_DECREF(name);
#ifdef Py_TARGET_ABI3T
        return PyModule_FromSlotsAndSpec(bundled[i].init(), spec);
#else
        PyObject *def = bundled[i].init();
        if (!def) return NULL;
        if (PyObject_TypeCheck(def, &PyModuleDef_Type))
            return PyModule_FromDefAndSpec((PyModuleDef *)def, spec);
        return def; /* single-phase init: already a module */
#endif
    }
    PyErr_Format(PyExc_ImportError, "%%U is not in the bundle", name);
    Py_DECREF(name);
    return NULL;
}

/* exec(module): run the body of a module made by create(). */
static PyObject *bundle_exec(PyObject *self, PyObject *module) {
#ifdef Py_TARGET_ABI3T
    if (PyModule_Exec(module) < 0) return NULL;
#else
    PyModuleDef *def = PyModule_GetDef(module);
    if (!def) {
        if (PyErr_Occurred()) return NULL;
        Py_RETURN_NONE;
    }
    if (def->m_slots && PyModule_ExecDef(module, def) < 0) return NULL;
#endif
    Py_RETURN_NONE;
}

static PyMethodDef bundle_methods[] = {
    {"names", bundle_names, METH_NOARGS, "The modules in the bundle."},
    {"create", bundle_create, METH_O, "create(spec): make a bundled module."},
    {"exec", bundle_exec, METH_O, "exec(module): execute a bundled module."},
    {NULL, NULL, 0, NULL},
};

#ifdef Py_TARGET_ABI3T
PyABIInfo_VAR(bundle_abi);

static PySlot bundle_slots[] = {
    PySlot_STATIC_DATA(Py_mod_name, "%(name)s"),
    PySlot_DATA(Py_mod_abi, &bundle_abi),
    PySlot_STATIC_DATA(Py_mod_methods, bundle_methods),
    PySlot_DATA(Py_mod_multiple_interpreters, Py_MOD_MULTIPLE_INTERPRETERS_NOT_SUPPORTED),
    PySlot_DATA(Py_mod_gil, Py_MOD_GIL_NOT_USED),
    PySlot_END
};

PyMODEXPORT_FUNC PyModExport_%(leaf)s(void) { return bundle_slots; }
#else
static PyModuleDef_Slot bundle_slots[] = {
#ifdef Py_mod_multiple_interpreters
    {Py_mod_multiple_interpreters, Py_MOD_MULTIPLE_INTERPRETERS_NOT_SUPPORTED},
#endif
#ifdef Py_mod_gil
    {Py_mod_gil, Py_MOD_GIL_NOT_USED},
#endif
    {0, NULL},
};

static struct PyModuleDef bundle_module = {
    PyModuleDef_HEAD_INIT, "%(name)s", NULL, 0, bundle_methods, bundle_slots,
};

PyMODINIT_FUNC PyInit_%(leaf)s(void) { return PyModuleDef_Init(&bundle_module); }
#endif
"""


INIT_PREFIX = "PyModExport_" if abi3t else "PyInit_"


def init_symbol(mod_name):
    return INIT_PREFIX + mod_name.replace(".", "_")


def make_bundle(modules):
    """One extension holding every module in `modules` (Extensions of one C
    source each)."""
    names = sorted(ext.name for ext in modules)
    source = BUNDLE_SOURCE % {
        "prototypes": "\n".join(
            f"bundle_init {init_symbol(name)}(void);" for name in names
        ),
        "entries": "\n".join(
            f'    {{"{name}", {init_symbol(name)}}},' for name in names
        ),
        "name": BUNDLE_NAME,
        "leaf": BUNDLE_NAME.rpartition(".")[2],
    }
    path = pathlib.Path("src", *BUNDLE_NAME.split(".")).with_suffix(".c")
    path.parent.mkdir(parents=True, exist_ok=True)
    if not path.exists() or path.read_text() != source:
        path.write_text(source)

    bundle = make_extension(BUNDLE_NAME, [str(path)])
    # Only the bundle's own init function is exported: the modules' are called
    # from inside it.
    no_export = (
        ("PyMODEXPORT_FUNC", "PySlot *") if abi3t else ("CYTHON_NO_PYINIT_EXPORT", None)
    )
    # Every module's init function is named after its last component alone
    # (`PyInit_frame` for av.frame, av.audio.frame and av.video.frame), so
    # each source is compiled with its own renamed to the full path.
    bundle.module_macros = {}
    for ext in modules:
        (source_path,) = ext.sources
        bundle.sources.append(source_path)
        leaf = ext.name.rpartition(".")[2]
        rename = (INIT_PREFIX + leaf, init_symbol(ext.name))
        bundle.module_macros[source_path] = [no_export, rename]
    return bundle


class build_bundle(build_ext):
    """Compiles the bundle's sources one by one, each with its own macros,
    in parallel, and only those that changed. A release build (one without
    --debug) is optimized for size."""

    def accepts(self, flags):
        """Whether the compiler and the linker both take `flags`."""
        with tempfile.TemporaryDirectory() as tmp:
            source = os.path.join(tmp, "probe.c")
            pathlib.Path(source).write_text("int probe(void) { return 0; }\n")
            try:
                objects = self.compiler.compile(
                    [source], output_dir=tmp, extra_postargs=flags
                )
                self.compiler.link_shared_object(
                    objects, os.path.join(tmp, "probe.so"), extra_postargs=flags
                )
            except (CompileError, LinkError):
                return False
        return True

    def size_flags(self):
        """The (compiler, linker) arguments that make a release build small.

        The code here is glue between Python and FFmpeg, which is where the
        time goes, so it is built for size, with -Os: that costs no speed
        that can be measured. -Oz is a third smaller still, but calls into
        PyAV then take half as long again.
        An -O level in CFLAGS is left alone.
        """
        if self.debug:
            return [], []
        chosen = re.search(r"(^|\s)[-/]O", os.environ.get("CFLAGS", ""))
        if self.compiler.compiler_type == "msvc":
            # setuptools already asks for link-time code generation.
            return ([] if chosen else ["/O1"]) + ["/Gw"], []

        compile_args = ["-fvisibility=hidden"]
        level = [] if chosen else ["-Os"]
        compile_args += level
        # Without the names of the thousands of static functions, which are
        # about a quarter of the file.
        link_args = ["-Wl,-x,-S" if sys.platform == "darwin" else "-Wl,--strip-all"]
        # Link-time optimization drops what one module leaves unused and
        # shares code between them.
        if self.accepts(["-flto"]):
            compile_args.append("-flto")
            link_args += ["-flto", *level]
        return compile_args, link_args

    def build_extension(self, ext):
        module_macros = getattr(ext, "module_macros", None)
        if module_macros is None:
            return super().build_extension(ext)

        macros = ext.define_macros + [(undef,) for undef in ext.undef_macros]
        size_compile_args, size_link_args = self.size_flags()
        extra_args = (ext.extra_compile_args or []) + size_compile_args

        # Apart from objects a per-module build may have left behind: those
        # were compiled without the module macros.
        build_temp = os.path.join(self.build_temp, "bundle")

        def compile_one(source):
            (obj,) = self.compiler.object_filenames([source], output_dir=build_temp)
            if (
                not self.force
                and os.path.exists(obj)
                and os.path.getmtime(obj) >= os.path.getmtime(source)
            ):
                return obj
            self.compiler.compile(
                [source],
                output_dir=build_temp,
                macros=macros + module_macros.get(source, []),
                include_dirs=ext.include_dirs,
                debug=self.debug,
                extra_postargs=extra_args,
            )
            return obj

        workers = self.parallel or os.cpu_count() or 1
        with concurrent.futures.ThreadPoolExecutor(workers) as pool:
            objects = list(pool.map(compile_one, ext.sources))

        self.compiler.link_shared_object(
            objects + (ext.extra_objects or []),
            self.get_ext_fullpath(ext.name),
            libraries=self.get_libraries(ext),
            library_dirs=ext.library_dirs,
            runtime_library_dirs=ext.runtime_library_dirs,
            extra_postargs=(ext.extra_link_args or []) + size_link_args,
            export_symbols=self.get_export_symbols(ext),
            debug=self.debug,
            build_temp=self.build_temp,
            target_lang=ext.language or self.compiler.detect_language(ext.sources),
        )


ext_modules = [make_bundle(ext_modules)]

package_folders = pathlib.Path(IMPORT_NAME).glob("**/")
package_data = {".".join(pckg.parts): ["*.pyi", "*.typed"] for pckg in package_folders}


setup(
    packages=find_packages(include=[f"{IMPORT_NAME}*"]),
    package_data=package_data,
    ext_modules=ext_modules,
    cmdclass={"build_ext": build_bundle},
    options=options,
)
