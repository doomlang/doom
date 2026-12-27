import { byteAt } from "std/bytes";
import { Token } from "../frontend/tokens.dm";

// Keep this set aligned with the Rust C header's keywords and typedefs.
function packed(source: &ByteBuffer, start: i32, end: i32): i64 {
    let value: i64 = 0;
    let offset = start;
    while (offset < end) {
        value = value * 128 + (byteAt(source, offset) as i64);
        offset = offset + 1;
    }
    return value;
}

export function reservedCName(source: &ByteBuffer, name: Token): bool {
    const length = name.end - name.start;
    if (length < 2 || length > 14) { return false; }
    let split = name.end;
    if (length > 8) { split = name.start + 8; }
    const prefix = packed(&source, name.start, split);
    const suffix = packed(&source, split, name.end);
    if (length == 2) {
        if (prefix == 12911) { return true; } // do
        if (prefix == 13542) { return true; } // if
    }
    if (length == 3) {
        if (prefix == 1685490) { return true; } // for
        if (prefix == 1734516) { return true; } // int
    }
    if (length == 4) {
        if (prefix == 205355631) { return true; } // auto
        if (prefix == 207353836) { return true; } // bool
        if (prefix == 209222117) { return true; } // case
        if (prefix == 209334514) { return true; } // char
        if (prefix == 213596645) { return true; } // else
        if (prefix == 213629677) { return true; } // enum
        if (prefix == 217840239) { return true; } // goto
        if (prefix == 228325223) { return true; } // long
        if (prefix == 245152485) { return true; } // true
        if (prefix == 249296100) { return true; } // void
    }
    if (length == 5) {
        if (prefix == 25641613292) { return true; } // _Bool
        if (prefix == 26547417323) { return true; } // break
        if (prefix == 26809711092) { return true; } // const
        if (prefix == 27585624549) { return true; } // false
        if (prefix == 27608740084) { return true; } // float
        if (prefix == 31090014580) { return true; } // short
        if (prefix == 31639369710) { return true; } // union
        if (prefix == 32163657317) { return true; } // while
    }
    if (length == 6) {
        if (prefix == 3466017158757) { return true; } // double
        if (prefix == 3502790769006) { return true; } // extern
        if (prefix == 3637528655717) { return true; } // inline
        if (prefix == 3637544628212) { return true; } // int8_t
        if (prefix == 3944367356270) { return true; } // return
        if (prefix == 3979773457124) { return true; } // signed
        if (prefix == 3979813156838) { return true; } // sizeof
        if (prefix == 3982713763043) { return true; } // static
        if (prefix == 3982749430260) { return true; } // struct
        if (prefix == 3983535845864) { return true; } // switch
        if (prefix == 4018446890982) { return true; } // typeof
    }
    if (length == 7) {
        if (prefix == 420079174644963) { return true; } // _Atomic
        if (prefix == 420110591489908) { return true; } // _BitInt
        if (prefix == 430349766865139) { return true; } // alignas
        if (prefix == 430349766866918) { return true; } // alignof
        if (prefix == 443302570456692) { return true; } // default
        if (prefix == 465605697056756) { return true; } // int16_t
        if (prefix == 465605701185524) { return true; } // int32_t
        if (prefix == 465605707509748) { return true; } // int64_t
        if (prefix == 487834424982130) { return true; } // nullptr
        if (prefix == 514361201865446) { return true; } // typedef
        if (prefix == 518208986427380) { return true; } // uint8_t
    }
    if (length == 8) {
        if (prefix == 53769857853534451) { return true; } // _Alignas
        if (prefix == 53769857853536230) { return true; } // _Alignof
        if (prefix == 53778758118355704) { return true; } // _Complex
        if (prefix == 53796006952482019) { return true; } // _Generic
        if (prefix == 56224039483194085) { return true; } // continue
        if (prefix == 59597545419976692) { return true; } // intmax_t
        if (prefix == 59597546265030644) { return true; } // intptr_t
        if (prefix == 64624064869511922) { return true; } // register
        if (prefix == 64624480136884724) { return true; } // restrict
        if (prefix == 66330750247350260) { return true; } // uint16_t
        if (prefix == 66330750251479028) { return true; } // uint32_t
        if (prefix == 66330750257803252) { return true; } // uint64_t
        if (prefix == 66352909439972068) { return true; } // unsigned
        if (prefix == 66920014801434213) { return true; } // volatile
    }
    if (length == 9) {
        if (prefix == 53827137949219570 && suffix == 110) { return true; } // _Noreturn
        if (prefix == 56224039237680240 && suffix == 114) { return true; } // constexpr
        if (prefix == 66330750373887071 && suffix == 116) { return true; } // uintmax_t
        if (prefix == 66330750380489055 && suffix == 116) { return true; } // uintptr_t
    }
    if (length == 10) {
        if (prefix == 53782809868464364 && suffix == 6578) { return true; } // _Decimal32
        if (prefix == 53782809868464364 && suffix == 6964) { return true; } // _Decimal64
        if (prefix == 53805074437797729 && suffix == 14713) { return true; } // _Imaginary
    }
    if (length == 11) {
        if (prefix == 53782809868464364 && suffix == 809272) { return true; } // _Decimal128
        if (prefix == 59597541671991796 && suffix == 929780) { return true; } // int_fast8_t
    }
    if (length == 12) {
        if (prefix == 59597541671991796 && suffix == 103657460) { return true; } // int_fast16_t
        if (prefix == 59597541671991796 && suffix == 107786228) { return true; } // int_fast32_t
        if (prefix == 59597541671991796 && suffix == 114110452) { return true; } // int_fast64_t
        if (prefix == 59597541684637939 && suffix == 244199412) { return true; } // int_least8_t
        if (prefix == 65763535761256428 && suffix == 234418412) { return true; } // thread_local
        if (prefix == 66330750344605939 && suffix == 244199412) { return true; } // uint_fast8_t
    }
    if (length == 13) {
        if (prefix == 53853285709804127 && suffix == 29225447660) { return true; } // _Thread_local
        if (prefix == 59597541684637939 && suffix == 31242170356) { return true; } // int_least16_t
        if (prefix == 59597541684637939 && suffix == 31246299124) { return true; } // int_least32_t
        if (prefix == 59597541684637939 && suffix == 31252623348) { return true; } // int_least64_t
        if (prefix == 65252782293708769 && suffix == 31112919412) { return true; } // static_assert
        if (prefix == 65838233861861365 && suffix == 29766807788) { return true; } // typeof_unqual
        if (prefix == 66330750344605939 && suffix == 31242170356) { return true; } // uint_fast16_t
        if (prefix == 66330750344605939 && suffix == 31246299124) { return true; } // uint_fast32_t
        if (prefix == 66330750344605939 && suffix == 31252623348) { return true; } // uint_fast64_t
        if (prefix == 66330750344704737 && suffix == 31114276852) { return true; } // uint_least8_t
    }
    if (length == 14) {
        if (prefix == 53849295448338911 && suffix == 3364007541108) { return true; } // _Static_assert
        if (prefix == 66330750344704737 && suffix == 3982612082676) { return true; } // uint_least16_t
        if (prefix == 66330750344704737 && suffix == 3982616211444) { return true; } // uint_least32_t
        if (prefix == 66330750344704737 && suffix == 3982622535668) { return true; } // uint_least64_t
    }
    return false;
}
