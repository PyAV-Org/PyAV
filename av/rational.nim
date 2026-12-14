import libav as lib
import py/sys
from py/decimal import Decimal
from py/fractions import Fraction
from py/numbers import Integral, Rational, Real

# type: ignore
let `_ HASH_INF` = sys.hash_info.inf
type OrderClass = enum
  ## Where a value sits on the extended number line. The first four are in
  ## order, so they compare with `<`.
  ocNegInf = -1
  ocFinite = 0
  ocPosInf = 1
  ocUndef = 2      ## 0/0
  ocNan = 100      ## foreign NaN: unordered, every comparison is False
  ocUnknown = 101  ## not a real number: NotImplemented

type CmpOp = enum
  opLt, opLe, opGt, opGe

type AVRational* {.final.} = ref object of RootObj
  ## An exact rational number stored as two int32s, mirroring FFmpeg's
  ## ``AVRational``. It is a final class and cannot be subclassed.
  ##
  ## Values are always reduced to lowest terms with a positive denominator.
  ## Arithmetic between two :class:`AVRational` uses FFmpeg's ``av_mul_q``
  ## family: intermediates are computed in int64, then reduced back to int32,
  ## **approximating** the result if it does not fit. Arithmetic with other
  ## numeric types promotes to :class:`fractions.Fraction` (exact).
  ##
  ## Following FFmpeg, a zero denominator is allowed: ``1/0``, ``-1/0``
  ## (infinities) and ``0/0`` (undefined) exist and, like the unset value
  ## ``AVRational(0, 1)``, are falsy — so ``if rate:`` covers every
  ## not-a-real-value case that used to be ``None``.
  ##
  ## Every PyAV setter that accepts a :class:`fractions.Fraction` (e.g.
  ## ``stream.time_base``, ``codec_context.framerate``) also accepts an
  ## :class:`AVRational`.
  num* {.readonly.}: cint
  den* {.readonly.}: cint

proc `=init`(self: AVRational, num: PyObject = 0, den: PyObject = 1) =
  var (top, bottom) = (num, den)
  if builtins.type(num) isnot PyInt or builtins.type(den) isnot PyInt:
    if not isinstance(den, Integral):
      raise TypeError(&"AVRational(num, den) takes integers, not {builtins.type(den).`=name`}")

    if not isinstance(num, Integral):
      if den != 1:
        raise TypeError(&"AVRational(num, den) takes integers, not {builtins.type(num).`=name`}")

      if not isinstance(num, (Real, Decimal)):
        raise TypeError(&"AVRational() argument must be a number, not {builtins.type(num).`=name`}")

      # A single number (float, Decimal, Fraction, ...) is converted exactly.
      let frac = Fraction(num)
      (top, bottom) = (frac.numerator, frac.denominator)
  var n64, d64: clonglong
  var n, d: cint
  try:
    (n64, d64) = (top, bottom)
    if lib.av_reduce(addr n, addr d, n64, d64, high(int32)) == 0:
      raise OverflowError
  except OverflowError:
    let value = (if top is num: &"{num}/{den}" else: &"{num!r}")
    raise OverflowError(&"{value} cannot be reduced to fit in int32") from nil

  self.num = n
  self.den = d

proc q(self: AVRational): lib.AVRational {.raises: [].} =
  result.num = self.num
  result.den = self.den

proc numerator(self: AVRational): cint {.def, property.} =
  ## Alias for :attr:`num`, for compatibility with :class:`numbers.Rational`
  ## (e.g. so ``fractions.Fraction(self)`` works).
  self.num

proc denominator(self: AVRational): cint {.def, property.} =
  ## Alias for :attr:`den`, for compatibility with :class:`numbers.Rational`.
  self.den

proc `=repr`(self: AVRational): PyStr =
  &"AVRational({self.num}, {self.den})"

proc `$`(self: AVRational): PyStr =
  &"{self.num}/{self.den}"

proc `=bool`(self: AVRational): bool =
  self.num != 0 and self.den != 0

proc `=float`(self: AVRational): float =
  if self.den == 0:
    if self.num == 0: NaN elif self.num > 0: Inf else: NegInf
  else:
    self.num / self.den

proc `=hash`(self: AVRational): PyObject =
  if self.den == 0:
    # ``1/0 == float("inf")``, so the two must hash alike.
    if self.num == 0:
      return hash((0, 0))
    if self.num > 0: `_ HASH_INF` else: -`_ HASH_INF`
  else:
    hash(Fraction(self.num, self.den))

proc `=reduce`(self: AVRational): PyTuple =
  (AVRational, (self.num, self.den))

proc `=eq`(self: AVRational, other: PyObject): PyObject =
  if builtins.type(other) is AVRational:
    let o: AVRational = other
    return self.num == o.num and self.den == o.den
  if self.den == 0:
    let cb = orderClass(other)
    if cb == ocUnknown: NotImplemented
    else: orderClass(self) == cb
  else:
    Fraction(self.num, self.den).`=eq`(other)

proc `=lt`(self: AVRational, other: PyObject): PyObject =
  let cb = orderClass(other)
  if self.den == 0 or cb != ocFinite: compare(self, cb, opLt)
  else: Fraction(self.num, self.den).`=lt`(other)

proc `=le`(self: AVRational, other: PyObject): PyObject =
  let cb = orderClass(other)
  if self.den == 0 or cb != ocFinite: compare(self, cb, opLe)
  else: Fraction(self.num, self.den).`=le`(other)

proc `=gt`(self: AVRational, other: PyObject): PyObject =
  let cb = orderClass(other)
  if self.den == 0 or cb != ocFinite: compare(self, cb, opGt)
  else: Fraction(self.num, self.den).`=gt`(other)

proc `=ge`(self: AVRational, other: PyObject): PyObject =
  let cb = orderClass(other)
  if self.den == 0 or cb != ocFinite: compare(self, cb, opGe)
  else: Fraction(self.num, self.den).`=ge`(other)

proc `=neg`(self: AVRational): AVRational =
  AVRational(-self.num, self.den)

proc `=mul`(self: AVRational, other: PyObject): PyObject =
  if builtins.type(other) is AVRational:
    let o: AVRational = other
    from_avrational(lib.av_mul_q(self.q(), o.q()))
  else:
    Fraction(self.num, self.den).`=mul`(other)

proc `=rmul`(self: AVRational, other: PyObject): PyObject =
  Fraction(self.num, self.den).`=rmul`(other)

proc `=truediv`(self: AVRational, other: PyObject): PyObject =
  if builtins.type(other) is AVRational:
    let o: AVRational = other
    if o.num == 0:
      raise ZeroDivisionError(&"{self} / {other}")

    from_avrational(lib.av_div_q(self.q(), o.q()))
  else:
    Fraction(self.num, self.den).`=truediv`(other)

proc `=rtruediv`(self: AVRational, other: PyObject): PyObject =
  Fraction(self.num, self.den).`=rtruediv`(other)

proc `=add`(self: AVRational, other: PyObject): PyObject =
  if builtins.type(other) is AVRational:
    let o: AVRational = other
    from_avrational(lib.av_add_q(self.q(), o.q()))
  else:
    Fraction(self.num, self.den).`=add`(other)

proc `=radd`(self: AVRational, other: PyObject): PyObject =
  Fraction(self.num, self.den).`=radd`(other)

proc `=sub`(self: AVRational, other: PyObject): PyObject =
  if builtins.type(other) is AVRational:
    let o: AVRational = other
    from_avrational(lib.av_sub_q(self.q(), o.q()))
  else:
    Fraction(self.num, self.den).`=sub`(other)

proc `=rsub`(self: AVRational, other: PyObject): PyObject =
  Fraction(self.num, self.den).`=rsub`(other)

proc orderClass(v: PyObject): OrderClass =
  if builtins.type(v) is AVRational:
    let o: AVRational = v
    if o.den != 0: ocFinite
    elif o.num == 0: ocUndef
    elif o.num > 0: ocPosInf
    else: ocNegInf
  elif isinstance(v, Rational):  # int, Fraction, ...
    ocFinite
  elif isinstance(v, Decimal):
    if v.is_nan(): ocNan
    elif not v.is_infinite(): ocFinite
    elif v > 0: ocPosInf
    else: ocNegInf
  elif isinstance(v, Real):  # float, numpy scalars, ...
    let f: cdouble = v
    if f != f: ocNan
    elif f == Inf: ocPosInf
    elif f == NegInf: ocNegInf
    else: ocFinite
  else:
    ocUnknown

# Returns object, not bint: NotImplemented must reach Python intact so the
# reflected operator gets a turn.
proc compare(a: AVRational, cb: OrderClass, op: CmpOp): PyObject =
  if cb == ocUnknown:
    return NotImplemented
  if cb == ocNan:
    return false
  let ca = orderClass(a)
  case op
  of opLt: ca < cb
  of opLe: ca <= cb
  of opGt: ca > cb
  of opGe: ca >= cb

proc from_avrational*(q: lib.AVRational): AVRational =
  result = AVRational.`=new`(AVRational)
  # FFmpeg does not guarantee reduced form
  if lib.av_reduce(addr result.num, addr result.den, q.num, q.den, high(int32)) == 0:
    # Only a magnitude of 2**31 can't be reduced to fit, and q already fits.
    result.num = q.num
    result.den = q.den

Rational.register(AVRational)
