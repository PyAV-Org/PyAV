import warnings

import cython
from cython.cimports.av.audio.format import AudioFormat
from cython.cimports.av.audio.frame import AudioFrame
from cython.cimports.av.audio.layout import AudioLayout
from cython.cimports.av.codec.hwaccel import HWDevice
from cython.cimports.av.error import err_check
from cython.cimports.av.filter.context import FilterContext, wrap_filter_context
from cython.cimports.av.filter.filter import Filter, wrap_filter
from cython.cimports.av.rational import AVRational
from cython.cimports.av.video.format import VideoFormat
from cython.cimports.av.video.frame import VideoFrame


@cython.cfunc
def _template_ctx(template):
    # A stream's format and layout passthroughs are deprecated, so read them
    # from its codec context. Frames and codec contexts are used directly.
    return getattr(template, "cctx", template)


# The fields in graph.pxd are ordered pointers first, then the two ints
# together, so there are no padding holes between them. `make pxdpad` checks
# this.
@cython.final
@cython.cclass
class Graph:
    """Graph(hw_device=None)

    A graph of audio and/or video filters.

    :param HWDevice hw_device: An optional hardware device for filters such as
        ``hwupload``. A reference is attached to every filter which declares
        ``AVFILTER_FLAG_HWDEVICE`` before that filter is initialized.
    """

    def __cinit__(self, hw_device=None):
        self.ptr = lib.avfilter_graph_alloc()
        if not self.ptr:
            raise MemoryError("Could not allocate AVFilterGraph")
        if hw_device is not None and not isinstance(hw_device, HWDevice):
            raise TypeError("hw_device must be an HWDevice or None")
        self._hw_device = hw_device
        self.configured = False
        self._name_counts = {}
        self._nb_filters_seen = 0
        self._context_by_ptr = {}
        self._context_by_type = {}

    def __dealloc__(self):
        if self.ptr:
            # This frees the graph, filter contexts, links, etc..
            lib.avfilter_graph_free(cython.address(self.ptr))

    @property
    def hw_device(self):
        """The hardware device supplied when this graph was created."""
        return self._hw_device

    @property
    def threads(self):
        """Maximum number of threads used by filters in this graph.

        Set to 0 for automatic thread count. Must be set before adding any
        filters to the graph.

        Wraps :ffmpeg:`AVFilterGraph.nb_threads`.
        """
        return self.ptr.nb_threads

    @threads.setter
    def threads(self, value: cython.int):
        if self.ptr.nb_filters:
            raise RuntimeError("Cannot change threads after filters have been added.")
        self.ptr.nb_threads = value

    @cython.cfunc
    def _get_unique_name(self, name: str) -> str:
        count = self._name_counts.get(name, 0)
        self._name_counts[name] = count + 1
        if count:
            return f"{name}_{count}"
        else:
            return name

    @cython.cfunc
    @cython.inline
    def _get_context_by_type(self, type_: str) -> list[FilterContext]:
        return self._context_by_type.get(type_, [])

    @cython.ccall
    def configure(self, auto_buffer: cython.bint = True, force: cython.bint = False):
        if self.configured and not force:
            return

        graph: cython.pointer[lib.AVFilterGraph] = self.ptr
        ret: cython.int
        with cython.nogil:
            ret = lib.avfilter_graph_config(graph, cython.NULL)
        err_check(ret)
        self.configured = True

        # We get auto-inserted stuff here.
        self._auto_register()

    def link_nodes(self, *nodes):
        """
        Links nodes together for simple filter graphs.
        """
        for c, n in zip(nodes, nodes[1:]):
            c.link_to(n)
        return self

    def add(self, filter, args=None, **kwargs):
        cy_filter: Filter
        if isinstance(filter, str):
            cy_filter = Filter(filter)
        elif isinstance(filter, Filter):
            cy_filter = filter
        else:
            raise TypeError("filter must be a string or Filter")

        name: str = self._get_unique_name(kwargs.pop("name", None) or cy_filter.name)
        ptr: cython.pointer[lib.AVFilterContext] = lib.avfilter_graph_alloc_filter(
            self.ptr, cy_filter.ptr, name
        )
        if not ptr:
            raise RuntimeError("Could not allocate AVFilterContext")

        if (
            self._hw_device is not None
            and cy_filter.ptr.flags & lib.AVFILTER_FLAG_HWDEVICE
        ):
            ptr.hw_device_ctx = lib.av_buffer_ref(self._hw_device.ptr)
            if not ptr.hw_device_ctx:
                raise MemoryError("Could not reference graph hardware device")

        # Manually construct this context (so we can return it).
        ctx: FilterContext = wrap_filter_context(self, cy_filter, ptr)
        ctx.init(args, **kwargs)
        self._register_context(ctx)
        # The new filter must be configured before it can push or pull.
        self.configured = False

        # There might have been automatic contexts added (e.g. resamplers,
        # fifos, and scalers). It is more likely to see them after the graph
        # is configured, but we want to be safe.
        self._auto_register()

        return ctx

    @cython.cfunc
    def _register_context(self, ctx: FilterContext) -> cython.void:
        name: str = ctx.filter.ptr.name
        self._context_by_ptr[cython.cast(cython.size_t, ctx.ptr)] = ctx
        self._context_by_type.setdefault(name, []).append(ctx)

    @cython.cfunc
    def _auto_register(self) -> cython.void:
        i: cython.int
        c_ctx: cython.pointer[lib.AVFilterContext]
        filter_: Filter
        py_ctx: FilterContext
        # We assume that filters are never removed from the graph. At this
        # point we don't expose that in the API, so we should be okay...
        for i in range(self._nb_filters_seen, self.ptr.nb_filters):
            c_ctx = self.ptr.filters[i]
            if cython.cast(cython.size_t, c_ctx) in self._context_by_ptr:
                continue
            filter_ = wrap_filter(c_ctx.filter)
            py_ctx = wrap_filter_context(self, filter_, c_ctx)
            self._register_context(py_ctx)
        self._nb_filters_seen = self.ptr.nb_filters

    def add_buffer(
        self,
        template=None,
        width=None,
        height=None,
        format=None,
        name=None,
        time_base=None,
    ):
        if template is not None:
            if width is None:
                width = template.width
            if height is None:
                height = template.height
            if format is None:
                format = _template_ctx(template).format
            if time_base is None:
                time_base = template.time_base

        if width is None:
            raise ValueError("missing width")
        if height is None:
            raise ValueError("missing height")
        if format is None:
            raise ValueError("missing format")
        if not time_base:
            warnings.warn(
                "missing time_base. Guessing 1/1000 time base. "
                "This is deprecated and may be removed in future releases.",
                DeprecationWarning,
            )
            time_base = AVRational(1, 1000)

        return self.add(
            "buffer",
            name=name,
            video_size=f"{width}x{height}",
            pix_fmt=str(int(VideoFormat(format))),
            time_base=str(time_base),
            pixel_aspect="1/1",
        )

    def add_abuffer(
        self,
        template=None,
        sample_rate=None,
        format=None,
        layout=None,
        channels=None,
        name=None,
        time_base=None,
    ):
        """
        Convenience method for adding `abuffer <https://ffmpeg.org/ffmpeg-filters.html#abuffer>`_.
        """

        if template is not None:
            if sample_rate is None:
                sample_rate = template.sample_rate
            if format is None:
                format = _template_ctx(template).format
            if layout is None:
                layout = _template_ctx(template).layout.name
            if channels is None:
                channels = template.channels
            if time_base is None:
                time_base = template.time_base

        if sample_rate is None:
            raise ValueError("missing sample_rate")
        if format is None:
            raise ValueError("missing format")
        if layout is None and channels is None:
            raise ValueError("missing layout or channels")
        if not time_base:
            time_base = AVRational(1, sample_rate)

        kwargs = {
            "sample_rate": f"{sample_rate}",
            "sample_fmt": AudioFormat(format).name,
            "time_base": f"{time_base}",
        }
        if layout:
            kwargs["channel_layout"] = AudioLayout(layout).name
        if channels:
            kwargs["channels"] = f"{channels}"

        return self.add("abuffer", name=name, **kwargs)

    def set_audio_frame_size(self, frame_size):
        """
        Set the audio frame size for the graphs `abuffersink`.
        See `av_buffersink_set_frame_size <https://ffmpeg.org/doxygen/trunk/group__lavfi__buffersink.html#ga359d7d1e42c27ca14c07559d4e9adba7>`_.
        """
        if not self.configured:
            raise ValueError("graph not configured")
        sinks = self._get_context_by_type("abuffersink")
        if not sinks:
            raise ValueError("missing abuffersink filter")
        for sink in sinks:
            lib.av_buffersink_set_frame_size(
                cython.cast(FilterContext, sink).ptr, frame_size
            )

    def push(self, frame, at: cython.int = -1):
        """Push a frame into the graph's buffer source(s).

        :param frame: An :class:`.AudioFrame` or :class:`.VideoFrame` to push into
            the matching buffer sources, or ``None`` to signal end of stream to
            every buffer source.
        :param int at: Index of a single buffer source to push to, for graphs with
            multiple inputs (e.g. ``overlay``). The default of ``-1`` pushes to
            every buffer source matching the frame's type.
        """
        if frame is None:
            contexts = self._get_context_by_type("buffer") + self._get_context_by_type(
                "abuffer"
            )
        elif isinstance(frame, VideoFrame):
            contexts = self._get_context_by_type("buffer")
        elif isinstance(frame, AudioFrame):
            contexts = self._get_context_by_type("abuffer")
        else:
            raise ValueError(
                f"can only AudioFrame, VideoFrame or None; got {type(frame)}"
            )

        if at >= 0:
            if at >= len(contexts):
                raise IndexError(
                    f"buffer source index {at} out of range; found {len(contexts)}"
                )
            contexts[at].push(frame)
            return

        for ctx in contexts:
            ctx.push(frame)

    def vpush(self, frame: VideoFrame | None, at: cython.int = -1):
        """Like :meth:`push`, but only for :class:`.VideoFrame`."""
        contexts = self._get_context_by_type("buffer")
        if at >= 0:
            if at >= len(contexts):
                raise IndexError(
                    f"buffer source index {at} out of range; found {len(contexts)}"
                )
            contexts[at].push(frame)
            return

        for ctx in contexts:
            ctx.push(frame)

    # TODO: Test complex filter graphs, add `at: int = 0` arg to pull() and vpull().
    def pull(self):
        vsinks = self._get_context_by_type("buffersink")
        asinks = self._get_context_by_type("abuffersink")

        nsinks = len(vsinks) + len(asinks)
        if nsinks != 1:
            raise ValueError(f"can only auto-pull with single sink; found {nsinks}")

        return (vsinks or asinks)[0].pull()

    def vpull(self):
        """Like `pull`, but only for VideoFrames."""
        vsinks = self._get_context_by_type("buffersink")
        nsinks = len(vsinks)
        if nsinks != 1:
            raise ValueError(f"can only auto-pull with single sink; found {nsinks}")

        return vsinks[0].pull()
