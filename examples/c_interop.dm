extern "C" {
    function host_bias(): c_int;
}

export extern "C" function doom_add(left: i64, right: c_int): i64 {
    return left + (right as i64);
}

export extern "C" unsafe function doom_add_bias(value: i64): i64 {
    return doom_add(value, host_bias());
}
