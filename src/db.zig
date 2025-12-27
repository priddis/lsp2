const std = @import("std");
const StringHandle = @import("StringTable.zig").StringHandle;
const FileHandle = enum(u32) { _ };

classes: std.ArrayListUnmanaged(Class),
methods: std.ArrayListUnmanaged(Method),
parameters: std.ArrayListUnmanaged(Parameter),

const Class = struct {
    name: StringHandle,
    file: FileHandle,
    offset: u32,
    methods: Method.Slice,
    fields: Field.Slice,
    const Slice = struct { offset: u32, length: u32 };
    const Index = enum(u32) {
        Object,
        String,
        Thread,
        Class,
        Enum,
        Number,
        Process,
        byte,
        Byte,
        short,
        Short,
        int,
        Integer,
        long,
        Long,
        boolean,
        Boolean,
        char,
        Character,
        float,
        Float,
        double,
        Double,
        _,
    };
};
const Field = struct {
    name: StringHandle,
    type: Class.Index,
    offset: u32,
    const Slice = struct { offset: u32, length: u32 };
    const Index = enum(u32) { _ };
};
const Method = struct {
    name: StringHandle,
    offset: u32,
    parameters: Parameter.Slice,
    references: MethodCall.Slice,
    const Slice = struct { offset: u32, length: u32 };
    const Index = enum(u32) { _ };
};
const Parameter = struct {
    name: StringHandle,
    type: Class.Index,
    offset: u32,
    const Slice = struct { offset: u32, length: u32 };
    const Index = enum(u32) { _ };
};
const MethodCall = struct {
    file: FileHandle,
    offset: u32,
    const Slice = struct { offset: u32, length: u32 };
    const Index = enum(u32) { _ };
};

// GoToDefinition(Method)
//      1. Determine type of local variable and parameters| a.doThing() -> var a = new myType();
//      2. Search local imports for full namespace type name| myType -> import com.namespace.myType -> Class.Index(com.namespace.myType)
//      3. Lookup class from class list for method slice| Classes[Class.Index(myType)] -> myType.methods
//      4. Search for method name match| Methods[myType.methods] == doThing()
//      5. Search parameters for matching types
//      6. Return file info and offset from Class.file and Method.offset

// FindReferences(Method)
//      1. GoToDefinition(Method) to lookup Method struct
//      2. Return references
