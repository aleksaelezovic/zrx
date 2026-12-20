//! A join only lends push to its producers. They can each finish their
//! own pipe without finishing the shared continuation.
const Flow = @import("pipe.zig").Flow;

pub fn Join(Owner: type, Item: type, Down: type, comptime access: enum { direct, serialized }) type {
    const shared = access == .serialized;
    return struct {
        owner: *Owner,
        down: Down,

        pub fn push(self: @This(), item: Item) !Flow {
            const owner = self.owner;
            if (shared) try owner.output_mutex.lock(owner.io);
            defer if (shared) owner.output_mutex.unlock(owner.io);
            if (owner.outputStopped()) return .done;
            errdefer owner.outputFailed();
            if (try self.down.push(item) == .done) {
                owner.outputDone();
                return .done;
            }
            return .more;
        }
    };
}
