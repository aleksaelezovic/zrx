//! An occurrence's labels are fixed before input specialization.
pub fn Metadata(comptime data: anytype) type {
    return struct {
        pub const value = data;
    };
}

pub fn fromSpec(Spec: type) type {
    return Metadata(if (@hasDecl(Spec, "meta")) Spec.meta else .{});
}
