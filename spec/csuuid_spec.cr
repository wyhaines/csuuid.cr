require "./spec_helper"
require "wait_group"

CHECKUUID = /^(........)-(....)-(....)-(....)-(............)/

describe CSUUID do
  it "creates a UUID randomly" do
    uuid = CSUUID.new
    uuid.to_s.should match CHECKUUID
  end

  it "to_s should function correctly" do
    uuid = CSUUID.new
    uuid.to_s.should eq "#{uuid}"
  end

  it "creates a CSUUID from another CSUUID" do
    original = CSUUID.new("000225c1-7d04-2b77-a940-79f659ccb685")
    copy = CSUUID.new(original)
    copy.should eq original

    original.bytes[15] = 0xff_u8

    copy.to_s.should eq "000225c1-7d04-2b77-a940-79f659ccb685"
  end

  it "copies the raw bytes of a UUID" do
    uuid = UUID.new("01234567-89ab-cdef-0123-456789abcdef")
    uuid.hexstring.should eq "0123456789abcdef0123456789abcdef"
    CSUUID.new(uuid).bytes.hexstring.should eq "0123456789abcdef0123456789abcdef"
  end

  it "creates a CSUUID from another CSUUID string" do
    uuid_1 = CSUUID.new
    uuid_2 = CSUUID.new(uuid_1.to_s)
    uuid_1.should eq uuid_2
  end

  it "generates a UUID from an explicit second/nanosecond displacement" do
    uuid = CSUUID.new(seconds: 9223372036, nanoseconds: 729262400)
    uuid.to_s.should match /000225c1-7d04-2b77-a940/
  end

  it "generates a UUID from an explicit second/nanosecond displacement and explicit identifier" do
    uuid = CSUUID.new(seconds: 9223372036, nanoseconds: 729262400, identifier: "79f659ccb685")
    uuid.to_s.should match /000225c1-7d04-2b77-a940-79f659ccb685/
  end

  it "pads short hex identifiers on the right and truncates long ones" do
    CSUUID.new(seconds: 9223372036_i64, nanoseconds: 729262400, identifier: "abcd")
      .to_s.should eq "000225c1-7d04-2b77-a940-abcd00000000"
    CSUUID.new(seconds: 9223372036_i64, nanoseconds: 729262400, identifier: "abcdef12")
      .to_s.should eq "000225c1-7d04-2b77-a940-abcdef120000"
    CSUUID.new(seconds: 9223372036_i64, nanoseconds: 729262400, identifier: "79f659ccb685ffff")
      .to_s.should eq "000225c1-7d04-2b77-a940-79f659ccb685"
  end

  it "truncates a long slice identifier to six bytes" do
    identifier = Bytes[0x79, 0xf6, 0x59, 0xcc, 0xb6, 0x85, 0xff, 0xff]

    CSUUID.new(seconds: 9223372036_i64, nanoseconds: 729262400, identifier: identifier)
      .to_s.should eq "000225c1-7d04-2b77-a940-79f659ccb685"
    CSUUID.new(identifier: identifier).bytes[10, 6].hexstring.should eq "79f659ccb685"
  end

  it "pads a short slice identifier on the right with zeros" do
    identifier = Bytes[0xab, 0xcd]

    CSUUID.new(seconds: 9223372036_i64, nanoseconds: 729262400, identifier: identifier)
      .to_s.should eq "000225c1-7d04-2b77-a940-abcd00000000"
  end

  it "generates a UUID from a timestamp, with or without an explicit identifier" do
    dt = ParseDate.parse("2020/07/29 09:15:37")
    uuid = CSUUID.new(dt)
    uuid.to_s.should match /000ed6b3-3539-0000-0000/

    dt = ParseDate.parse("2020/07/29 09:15:37").as(Time)
    uuid = CSUUID.new(timestamp: dt, identifier: "79f659ccb685")
    uuid.to_s.should match /000ed6b3-3539-0000-0000-79f659ccb685/
  end

  it "generates a UUID from just an identifier" do
    uuid = CSUUID.new(identifier: "79f659ccb685".hexbytes)
    uuid.to_s.should match /-79f659ccb685/
  end

  it "generates a UUID with a random identifier" do
    random_bytes = Random.new.random_bytes(6)
    uuid = CSUUID.new(identifier: random_bytes)
    uuid.to_s.should match /-#{random_bytes.hexstring}/
  end

  it "generates a UUID with the current time, but a random identifier, if initialized with no input" do
    uuid1 = CSUUID.new
    sleep 1.1.seconds
    uuid2 = CSUUID.new

    match_1 = CHECKUUID.match(uuid1.to_s)
    match_1.should_not be_nil
    match_2 = CHECKUUID.match(uuid2.to_s)
    match_2.should_not be_nil
    match_1.to_s.should_not eq match_2.to_s
    (!match_1.nil?) && (!match_2.nil?) && match_1[5].should_not eq match_2[5]
  end

  it "accurately returns the seconds and nanoseconds encoded within the UUID" do
    uuid = CSUUID.new(seconds: 9223372036, nanoseconds: 729262400)
    uuid.seconds_and_nanoseconds.should eq({9223372036, 729262400})
  end

  it "accurately returns the timestamp encoded within the UUID" do
    uuid = CSUUID.new(ParseDate.parse("2020/07/29 09:15:37"))
    uuid.timestamp.should eq(
      ParseDate.parse("2020/07/29 09:15:37").try &.in(Time::Location.local)
    )
  end

  it "reads updated timestamp fields after the bytes change" do
    uuid = CSUUID.new(seconds: 9223372036_i64, nanoseconds: 729262400)
    uuid.timestamp
    uuid.utc

    uuid.bytes[0, 4].fill(0_u8)

    uuid.seconds_and_nanoseconds.should eq({9223372036_i64, 0})
    uuid.timestamp.nanosecond.should eq 0
    uuid.utc.nanosecond.should eq 0
  end

  it "can produce two unique CSUUIDs consecutively" do
    uuid1 = CSUUID.unique
    uuid2 = CSUUID.unique
    uuid1.should_not eq uuid2
  end

  it "can generate a long sequence of unique CSUUIDs" do
    uuids = CSUUID.generate(10000)
    uuids.uniq.size.should eq uuids.size
  end

  it "compares and hashes by bytes after reading timestamps" do
    a = CSUUID.new(seconds: 9223372036_i64, nanoseconds: 729262400, identifier: "79f659ccb685")
    b = CSUUID.new("000225c1-7d04-2b77-a940-79f659ccb685")
    different = CSUUID.new("000225c1-7d04-2b77-a940-79f659ccb686")

    a.timestamp
    a.utc

    a.should eq b
    a.hash.should eq b.hash
    [a, b].uniq.size.should eq 1
    a.should_not eq different
  end

  it "can compare CSUUIDs via <=>" do
    uuid1 = CSUUID.new
    uuid2 = CSUUID.new
    (uuid1 <=> uuid2).should eq -1
    (uuid2 <=> uuid1).should eq 1
    (uuid1 <=> uuid1).should eq 0
  end

  it "can compare CSUUIDs via <" do
    uuid1 = CSUUID.new
    uuid2 = CSUUID.new
    (uuid1 < uuid2).should be_true
    (uuid2 < uuid1).should be_false
  end

  it "can compare CSUUIDs via >" do
    uuid1 = CSUUID.new
    uuid2 = CSUUID.new
    (uuid1 > uuid2).should be_false
    (uuid2 > uuid1).should be_true
  end

  it "can compare CSUUIDs via <=" do
    uuid1 = CSUUID.new
    uuid2 = CSUUID.new
    (uuid1 <= uuid2).should be_true
    (uuid2 <= uuid1).should be_false
    (uuid1 <= uuid1).should be_true
  end

  it "can compare CSUUIDs via >=" do
    uuid1 = CSUUID.new
    uuid2 = CSUUID.new
    (uuid1 >= uuid2).should be_false
    (uuid2 >= uuid1).should be_true
    (uuid1 >= uuid1).should be_true
  end

  it "can work with PCG32 as the generator" do
    CSUUID.prng = Random::PCG32.new
    uuid1 = CSUUID.unique
    uuid2 = CSUUID.unique
    CHECKUUID.match(uuid1.to_s).should_not be_nil
    CHECKUUID.match(uuid2.to_s).should_not be_nil
    uuid1.should_not eq uuid2
    uuid2.should be > uuid1
  end

  it "can benchmark against the system UUIDs" do
    CSUUID.prng = Random::PCG32.new

    puts

    Benchmark.ips do |benchmark|
      benchmark.report("CSUUID.unique") { CSUUID.unique }
      benchmark.report("CSUUID.new") { CSUUID.new }
      benchmark.report("UUID.v7") { UUID.v7 }
    end
  end

  it "uses ISAAC safely across threads" do
    previous_prng = CSUUID.prng
    begin
      CSUUID.prng = Random::ISAAC.new
      worker_count = 8
      iterations = 30_000
      context = Fiber::ExecutionContext::Parallel.new("csuuid stress", worker_count)
      ready = WaitGroup.new(worker_count)
      finished = WaitGroup.new(worker_count)
      unique_ids = Array.new(worker_count) { Array(CSUUID).new(iterations) }
      errors = Array(Exception?).new(worker_count, nil)

      worker_count.times do |index|
        context.spawn do
          ready.done
          ready.wait
          iterations.times do
            CSUUID.new
            unique_ids[index] << CSUUID.unique
            CSUUID.new(Time.utc)
          end
        rescue error
          errors[index] = error
        ensure
          finished.done
        end
      end

      finished.wait
      errors.compact.map { |error| "#{error.class}: #{error.message}" }.should be_empty
      unique_ids.flatten.uniq!.size.should eq worker_count * iterations
    ensure
      CSUUID.prng = previous_prng
    end
  end
end
