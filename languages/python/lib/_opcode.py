# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""_opcode for egpy. egpy compiles Python to machine code and has no
bytecode, so no opcode has any property and nothing can be disassembled.
This module lets opcode, dis and inspect be imported."""

ENABLE_SPECIALIZATION = False
ENABLE_SPECIALIZATION_FT = False


def stack_effect(opcode, oparg=None, /, *, jump=None):
    raise ValueError("egpy has no bytecode")


def is_valid(op):
    return False


def has_arg(op):
    return False


def has_const(op):
    return False


def has_name(op):
    return False


def has_jump(op):
    return False


def has_free(op):
    return False


def has_local(op):
    return False


def has_exc(op):
    return False


def get_intrinsic1_descs():
    return []


def get_intrinsic2_descs():
    return []


def get_special_method_names():
    return []


def get_nb_ops():
    return []


def get_executor(code, offset):
    raise ValueError("egpy has no bytecode")
