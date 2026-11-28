require "./version"
require "uuid"
require "time-ext"
require "random/isaac"
require "crystal/spin_lock"

# This struct wraps up a UUID that encodes a timestamp measured as seconds
# from the epoch (0001-01-01 00:00:00.0 UTC) observed at the location where
# the timestamp was generated, plus nanoseconds in the current second, plus
# 6 bytes for unique identification of the source -- this could be an
# IPV4 address with two null bytes, a MAC address, or some other sequence
# that will fit in 6 bytes.
#
# Nanoseconds will fit in an Int32 (4 bytes), but seconds since the epoch
# will not. The current number of seconds leaks a short distance into a
# 5th byte, meaning that in this class, it has to be represented by an
# Int64. This is problematic because a UID allows for 16 bytes, so the
# use of 8 for seconds and 4 for nanoseconds leaves only 4 bytes for system
# identification. It also leaves three bytes in the UUID as zeros because 8
# bytes for seconds is a lot of seconds.
#
# One solution is to combine the seconds and the nanoseconds into a single
# Int64 number. This requires math operations to do efficiently:
#     (seconds * 1000000000) + nanoseconds
# and then more math to extract the original numbers in order to reconstruct
# the original timestamp. This leaves 8 bytes for identification or other
# uniqueness information, which is lovely, but the math requirement is less
# lovely.
#
# The other options is to truncate 2 bytes off of the seconds, storing
# 6 bytes of seconds data. This leaves 6 bytes for identification.
#
# The current implementation chose option #2, as it is less work to generate
# a UUID if math is not involved.
#
# Thus, the byte structure of a CSUUID is as follows:
#
# ```plain
# +-------------+-----------------+------------+
# | nanoseconds |     seconds     | identifier |
# |    0..3     |      4..9       |   10..15   |
# +-------------+-----------------+------------+
# ```
#
# An argument could be made for decreasing the nanosecond resolution to something
# more granular, and adding those bytes to the identifier/entropy portion of the
# ID, but as designed this structure allows for very precise sorting of the IDs.
#
# The representational structure of the CSUUID, however, is itself sortable, as are the objects themselves.
#
# ```plain
# .00.0e.d9.eb.-.7e.05.-.08.ae.-.f2.9c.-.df.18.10.1c.4a.dc.
# ^      seconds       ^  nanoseconds  ^identifier/entropy^
# ```
#
struct CSUUID
  # CSUUID will work with any source of entropy that inherits from Random.
  # It defaults to `Random::ISAAC`.
  class_property prng : Random = Random::ISAAC.new
  @@mutex = Crystal::SpinLock.new
  # Serialize PRNG access. When both locks are needed, acquire @@mutex first.
  @@isaac_mutex = Crystal::SpinLock.new
  @@unique_identifier : Slice(UInt8) = Slice(UInt8).new(6, 0)
  @@unique_seconds_and_nanoseconds : Tuple(Int64, Int32) = {0_i64, 0_i32}

  # A getter to allow access to the raw byte buffer for the CSUUID.
  getter bytes : Slice(UInt8) = Slice(UInt8).new(16)
  @location : Time::Location = Time::Location.local

  # Generate a guaranteed unique (for this process) CSUUID.
  def self.unique
    @@mutex.sync do
      t = Time.local
      if t.internal_nanoseconds == @@unique_seconds_and_nanoseconds[1] &&
         t.internal_seconds == @@unique_seconds_and_nanoseconds[0]
        increment_unique_identifier
      else
        @@unique_seconds_and_nanoseconds = {t.internal_seconds, t.internal_nanoseconds}
        @@unique_identifier = @@isaac_mutex.sync { prng.random_bytes(6) }
      end

      new(
        @@unique_seconds_and_nanoseconds[0],
        @@unique_seconds_and_nanoseconds[1],
        @@unique_identifier
      )
    end
  end

  # Generate a sequence of CSUUIDS of the requested *count* length.
  def self.generate(count)
    result = [] of CSUUID
    count.times { result << unique }

    result
  end

  # :nodoc:
  def self.increment_unique_identifier
    5.downto(0) do |position|
      new_byte_value = @@unique_identifier[position] &+= 1
      break unless new_byte_value == 0
    end

    @@unique_identifier
  end

  # Create a new CSUUID from the string representation of a UUID, with or without dashes.
  # If the string represents a CSUUID, the new CSUUID will be a copy of the original. If
  # the string represents a traditional UUID, the new CSUUID will have a different byte
  # order from the original.
  def initialize(uuid : String)
    hb = uuid.tr("-", "").hexbytes
    @bytes[0..3].copy_from(hb[6..9])
    @bytes[4..9].copy_from(hb[0..5])
    @bytes[10..15].copy_from(hb[10..15])
  end

  # Copy the raw bytes of a UUID and interpret them using the CSUUID layout.
  def initialize(uuid : UUID)
    bytes = uuid.bytes
    @bytes = bytes.to_slice.dup
  end

  # Create a new CSUUID with a copy of the original's bytes.
  def initialize(uuid : CSUUID)
    @bytes = uuid.bytes.dup
  end

  # Create a new CSUUID from the given seconds, nanoseconds, and optional identifier/entropy.
  def initialize(seconds : Int64, nanoseconds : Int32, identifier : Slice(UInt8) | String | Nil = nil)
    initialize_impl(seconds, nanoseconds, identifier)
  end

  # Create a new CSUUID from the given Time object and optional identifier/entropy.
  def initialize(timestamp : Time, identifier : Slice(UInt8) | String | Nil = nil)
    initialize_impl(timestamp.internal_seconds, timestamp.internal_nanoseconds, identifier)
  end

  # Create a new CSUUID from the given identifier/entropy value alone.
  def initialize(identifier : Slice(UInt8) | Nil = nil)
    t = Time.utc
    initialize_impl(t.internal_seconds, t.internal_nanoseconds, identifier)
  end

  private def initialize_impl(seconds : Int64, nanoseconds : Int32, identifier : Slice(UInt8) | String | Nil)
    id = identifier.is_a?(String) ? identifier.hexbytes : identifier

    IO::ByteFormat::BigEndian.encode(seconds, @bytes[2, 8])
    IO::ByteFormat::BigEndian.encode(nanoseconds, @bytes[0, 4])

    # Random::ISAAC#random_bytes isn't threadsafe: concurrent calls can
    # raise IndexError (still true as of Crystal 1.22.3), so every
    # prng.random_bytes call goes through @@isaac_mutex. Worth fixing
    # in Random::ISAAC and sending upstream as a PR.
    id ||= @@isaac_mutex.sync { CSUUID.prng.random_bytes(6) }
    @bytes[10, 6].copy_from(id[0, Math.min(id.size, 6)])
  end

  # This returns a tuple containing the seconds since the epoch as well
  # as the nanoseconds in the current second for the UUID.
  def seconds_and_nanoseconds : Tuple(Int64, Int32)
    long_seconds = Slice(UInt8).new(8)
    long_seconds[2, 6].copy_from(@bytes[4, 6])
    {
      IO::ByteFormat::BigEndian.decode(Int64, long_seconds),
      IO::ByteFormat::BigEndian.decode(Int32, @bytes[0, 4]),
    }
  end

  # Return a Time object representing the timestamp encoded into the UUID as local time.
  def timestamp : Time
    seconds, nanoseconds = seconds_and_nanoseconds
    Time.new(seconds: seconds, nanoseconds: nanoseconds, location: @location)
  end

  # Return a Time object representing the timestamp encoded into the UUID as UTC time.
  def utc : Time
    seconds, nanoseconds = seconds_and_nanoseconds
    Time.utc(seconds: seconds, nanoseconds: nanoseconds)
  end

  # Return the String representation of the UUID.
  def to_s(io : IO) : Nil
    hs = @bytes.hexstring
    io << "#{hs[8..15]}-#{hs[16..19]}-#{hs[0..3]}-#{hs[4..7]}-#{hs[20..31]}"
  end

  def_equals_and_hash @bytes

  # Compare two CSUUID objects, returning -1 if the first is less than the second,
  # 0 if they are equal, and 1 if the first is greater than the second.
  def <=>(other : CSUUID)
    s, ns = seconds_and_nanoseconds
    s_val, ns_val = other.seconds_and_nanoseconds
    r = s <=> s_val
    return r unless r == 0

    r = ns <=> ns_val
    return r unless r == 0

    to_s <=> other.to_s
  end

  # Returns `true` if `self` is less than *other*.
  def <(other : CSUUID) : Bool
    (self <=> other) == -1
  end

  # Returns `true` if `self` is greater than *other*.
  def >(other : CSUUID) : Bool
    (self <=> other) == 1
  end

  # Returns `true` if `self` is less than or equal to *other*.
  def <=(other : CSUUID) : Bool
    self == other || self < other
  end

  # Returns `true` if `self` is greater than or equal to *other*.
  def >=(other : CSUUID) : Bool
    self == other || self > other
  end
end
