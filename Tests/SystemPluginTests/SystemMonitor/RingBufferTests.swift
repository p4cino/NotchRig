import Testing

@testable import PluginSystemMonitor

struct RingBufferTests {
  @Test func startsEmpty() {
    let buffer = RingBuffer<Int>(capacity: 3)
    #expect(buffer.isEmpty)
    #expect(!buffer.isFull)
    #expect(buffer.values.isEmpty)
    #expect(buffer.last == nil)
    #expect(buffer.capacity == 3)
  }

  @Test func keepsInsertionOrderUntilFull() {
    var buffer = RingBuffer<Int>(capacity: 3)
    buffer.append(1)
    buffer.append(2)
    #expect(buffer.values == [1, 2])
    #expect(buffer.count == 2)
    #expect(buffer.last == 2)
    buffer.append(3)
    #expect(buffer.isFull)
    #expect(buffer.values == [1, 2, 3])
  }

  @Test func overwritesTheOldestValueOnceFull() {
    var buffer = RingBuffer<Int>(capacity: 3)
    for value in 1...5 {
      buffer.append(value)
    }
    #expect(buffer.values == [3, 4, 5])
    #expect(buffer.count == 3)
    #expect(buffer.last == 5)
  }

  @Test func staysOrderedAfterManyWraps() {
    var buffer = RingBuffer<Int>(capacity: 4)
    for value in 0..<103 {
      buffer.append(value)
    }
    #expect(buffer.values == [99, 100, 101, 102])
  }

  @Test func removeAllStartsOver() {
    var buffer = RingBuffer<Int>(capacity: 3)
    for value in 1...4 {
      buffer.append(value)
    }
    buffer.removeAll()
    #expect(buffer.isEmpty)
    #expect(buffer.values.isEmpty)
    buffer.append(9)
    #expect(buffer.values == [9])
  }

  @Test func singleSlotKeepsTheNewestValue() {
    var buffer = RingBuffer<Int>(capacity: 1)
    buffer.append(1)
    buffer.append(2)
    #expect(buffer.values == [2])
  }
}
