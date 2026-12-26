/// A fixed-capacity history that overwrites its oldest value once full.
///
/// The storage is allocated once in `init`; appending never allocates.
struct RingBuffer<Element: Sendable>: Sendable {
  let capacity: Int
  private var storage: [Element?]
  /// Index the next value is written to.
  private var head = 0
  private(set) var count = 0

  init(capacity: Int) {
    precondition(capacity > 0, "A ring buffer needs room for at least one value")
    self.capacity = capacity
    storage = Array(repeating: nil, count: capacity)
  }

  var isEmpty: Bool { count == 0 }
  var isFull: Bool { count == capacity }

  /// The stored values, oldest first.
  var values: [Element] {
    let start = isFull ? head : 0
    return (0..<count).compactMap { storage[(start + $0) % capacity] }
  }

  var last: Element? {
    isEmpty ? nil : storage[(head + capacity - 1) % capacity]
  }

  mutating func append(_ value: Element) {
    storage[head] = value
    head = (head + 1) % capacity
    count = min(count + 1, capacity)
  }

  mutating func removeAll() {
    for index in storage.indices {
      storage[index] = nil
    }
    head = 0
    count = 0
  }
}
