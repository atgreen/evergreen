# enum from CPython 3.14's library: metaclasses, __prepare__ and descriptors.
import enum
from enum import Enum, IntEnum, Flag, IntFlag, auto, unique, StrEnum

class Color(Enum):
    RED = 1
    GREEN = 2
    BLUE = 3
    def describe(self):
        return f"{self.name} is {self.value}"

print(Color.RED, repr(Color.GREEN), Color(3), Color["RED"], Color.RED.name, Color.RED.value)
print(list(Color), len(Color), Color.RED is Color(1), Color.RED == Color.GREEN, Color.BLUE.describe())
print(isinstance(Color.RED, Color), type(Color.RED) is Color, Color.RED in Color, hash(Color.RED) == hash(Color.RED))
print([m.name for m in Color], Color.__members__["BLUE"], {Color.RED: "r"}[Color.RED])
try:
    Color(9)
except ValueError as e:
    print("ValueError", e)
try:
    Color.RED = 5
except AttributeError as e:
    print("AttributeError")

class Number(IntEnum):
    ONE = 1
    TWO = 2
print(Number.ONE + Number.TWO, Number.TWO > Number.ONE, int(Number.TWO), Number.ONE == 1, sorted([Number.TWO, Number.ONE]), repr(Number.ONE), str(Number.TWO))

class Perm(Flag):
    R = auto()
    W = auto()
    X = auto()
print(Perm.R | Perm.W, (Perm.R | Perm.W).value, Perm.R in (Perm.R | Perm.X), Perm(5), bool(Perm.R & Perm.W), ~Perm.R, list(Perm))

class Mode(IntFlag):
    A = 1
    B = 2
    C = 4
print(Mode.A | Mode.C, int(Mode.A | Mode.B), Mode(6), Mode.A | 8, 3 & Mode.B)

class Auto(Enum):
    X = auto()
    Y = auto()
    Z = "zed"
print(Auto.X.value, Auto.Y.value, Auto.Z.value)

class Word(StrEnum):
    HI = auto()
    BYE = "goodbye"
print(Word.HI, Word.BYE.upper(), Word.HI == "hi", f"{Word.BYE}")

try:
    @unique
    class Dup(Enum):
        A = 1
        B = 1
except ValueError as e:
    print("duplicate values")

Animal = Enum("Animal", "ANT BEE CAT")
print(list(Animal), Animal.BEE.value)

class Planet(Enum):
    EARTH = (5.97e24, 6.37e6)
    MARS = (6.42e23, 3.39e6)
    def __init__(self, mass, radius):
        self.mass = mass
        self.radius = radius
    @property
    def gravity(self):
        return round(6.67e-11 * self.mass / (self.radius * self.radius), 2)
print(Planet.EARTH.gravity, Planet.MARS.mass, Planet.EARTH.value)

class Shape(Enum):
    SQUARE = 2
    DIAMOND = 2
    @classmethod
    def default(cls):
        return cls.SQUARE
print(Shape.DIAMOND, Shape.default(), list(Shape), Shape.DIAMOND is Shape.SQUARE)
