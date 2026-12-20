"""Only the existing FEAT packet size calculation is used by the power estimator."""

import struct

_FEAT_HDR = struct.Struct("<BBBBIB")


def frames_per_packet(n_coeffs: int, max_payload: int) -> int:
    return min(255, (max_payload - _FEAT_HDR.size) // n_coeffs)
