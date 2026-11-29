# SPDX-FileCopyrightText: 2026 CoreTensor Inc.
# SPDX-License-Identifier: CERN-OHL-S-2.0
#
"""
FPU Microcode Constants Generator

Generates high-precision constants for CORDIC and transcendental functions.
All values computed to 80-bit extended precision using Python Decimal library.
"""

from decimal import Decimal, getcontext
from typing import List, Optional, Tuple
import math

# Set precision high enough for 80-bit floats (64-bit mantissa = ~20 decimal digits)
getcontext().prec = 25

class ConstantGenerator:
    """Generate mathematical constants for FPU microcode"""
    
    def __init__(self):
        self.constants = {}
        self.cordic_angles = []
        self.cordic_k = None
        
    def generate_all(self):
        """Generate all constants"""
        self._generate_cordic_tables()
        self._generate_pow2_neg_tables()
        self._generate_math_constants()
        
    def _generate_cordic_tables(self):
        """Generate CORDIC rotation angle tables
        
        CORDIC computes trig functions by rotating vectors in small increments.
        Table contains: atan(2^-i) for i = 0 to 66 (67 iterations for full precision)
        """
        # Calculate atan(2^-i) for i = 0..66
        self.cordic_angles = []
        for i in range(67):
            # atan(2^-i) using high precision
            arg = Decimal(2) ** (-i)
            angle = Decimal(str(math.atan(float(arg))))
            self.cordic_angles.append((i, angle))
        
        # Calculate CORDIC gain factor K
        # K = product of sqrt(1 + 2^(-2i)) for i=0..66
        k = Decimal(1)
        for i in range(67):
            factor = Decimal(1) + Decimal(2) ** (-2 * i)
            k = k * factor.sqrt()
        
        self.cordic_k = k
        
        # Store in constants table
        for i, angle in self.cordic_angles:
            self.constants[f"CORDIC_ATAN_{i}"] = angle
        self.constants["CORDIC_K"] = self.cordic_k
        self.constants["CORDIC_K_INV"] = Decimal(1) / self.cordic_k
    
    def _generate_pow2_neg_tables(self):
        """Generate 2^(-i) tables for CORDIC shift amounts
        
        For floating-point CORDIC, we need 2^(-i) for i = 0..66
        to compute: x' = x - y * 2^(-i), etc.
        These go at ROM indices 89-155 for indexed CONST access.
        """
        for i in range(67):
            value = Decimal(2) ** (-i)
            self.constants[f"POW2_NEG_{i}"] = value
        
        # Special value for FXTRACT of zero: log2(0) = -infinity
        # Represented as x87 negative infinity
        self.constants["NEG_INF"] = None  # Special handling in to_float80_hex
    
    def _generate_math_constants(self):
        """Generate standard math constants"""
        # Pi and related
        pi = Decimal(str(math.pi))
        self.constants["PI"] = pi
        self.constants["PI_2"] = pi / Decimal(2)      # π/2
        self.constants["PI_4"] = pi / Decimal(4)      # π/4
        self.constants["PI_INV"] = Decimal(1) / pi    # 1/π
        self.constants["TWO_PI"] = pi * Decimal(2)    # 2π
        
        # Natural log base e
        e = Decimal(str(math.e))
        self.constants["E"] = e
        
        # Natural logarithms
        ln2 = Decimal(str(math.log(2)))
        ln10 = Decimal(str(math.log(10)))
        self.constants["LN2"] = ln2
        self.constants["LN10"] = ln10
        self.constants["LN2_INV"] = Decimal(1) / ln2    # 1/ln(2) for log2 conversion
        self.constants["LN10_INV"] = Decimal(1) / ln10  # 1/ln(10)
        
        # Log base 2 and 10 constants
        self.constants["LOG2_E"] = Decimal(1) / ln2     # log2(e) = 1/ln(2)
        self.constants["LOG10_E"] = Decimal(1) / ln10   # log10(e) = 1/ln(10)
        self.constants["LOG2_10"] = Decimal(str(math.log2(10)))
        self.constants["LOG10_2"] = Decimal(str(math.log10(2)))
        
        # Special values
        self.constants["ZERO"] = Decimal(0)
        self.constants["ONE"] = Decimal(1)
        self.constants["TWO"] = Decimal(2)
        self.constants["HALF"] = Decimal("0.5")
        
        # sqrt(2) - useful for trig
        self.constants["SQRT2"] = Decimal(2).sqrt()
        self.constants["SQRT2_INV"] = Decimal(1) / Decimal(2).sqrt()
        
    def to_float80_hex(self, value: Optional[Decimal]) -> Tuple[int, int, int]:
        """Convert Decimal to x87 80-bit extended precision format
        
        Returns: (sign, exponent, mantissa) as integers
        
        80-bit format:
        - bit 79: sign (1 bit)
        - bits 78-64: biased exponent (15 bits, bias = 16383)
        - bits 63-0: mantissa (64 bits, explicit integer bit)
        """
        # Handle special infinity value
        if value is None:
            # Negative infinity: sign=1, exp=0x7FFF, mantissa=0x8000000000000000
            return (1, 0x7FFF, 0x8000000000000000)
        
        if value == 0:
            return (0, 0, 0)
        
        # Extract sign
        sign = 1 if value < 0 else 0
        abs_value = abs(value)
        
        # Find exponent (unbiased)
        # log2(abs_value) gives us the exponent
        import math
        exp_unbias = math.floor(math.log2(float(abs_value)))
        exp_bias = exp_unbias + 16383  # Add bias
        
        # Normalize mantissa: value = 1.mantissa × 2^exp
        # Scale to 64-bit integer (with explicit leading 1)
        normalized = abs_value / (Decimal(2) ** exp_unbias)
        mantissa_scaled = normalized * (Decimal(2) ** 63)
        mantissa = int(mantissa_scaled)
        
        # Ensure mantissa has explicit integer bit set
        mantissa |= (1 << 63)
        
        return (sign, exp_bias & 0x7FFF, mantissa & 0xFFFFFFFFFFFFFFFF)
    
    def format_vhdl_constant(self, name: str, value: Decimal) -> str:
        """Format constant as VHDL constant declaration"""
        sign, exp, mantissa = self.to_float80_hex(value)
        
        # Pack into 80-bit hex string
        packed = (sign << 79) | (exp << 64) | mantissa
        hex_str = f'x"{packed:020X}"'
        
        return f"constant {name} : std_logic_vector(79 downto 0) := {hex_str};"
    
    def get_constant_rom_data(self) -> List[Tuple[int, str, Decimal]]:
        """Get constant ROM data as list of (index, name, value)
        
        Returns constants in order for ROM addressing:
        0-66: CORDIC angles
        67: CORDIC K factor
        68: CORDIC 1/K
        69+: Other math constants
        """
        rom_data = []
        
        # CORDIC angles (indices 0-66)
        for i in range(67):
            name = f"CORDIC_ATAN_{i}"
            rom_data.append((i, name, self.constants[name]))
        
        # CORDIC K factors
        rom_data.append((67, "CORDIC_K", self.constants["CORDIC_K"]))
        rom_data.append((68, "CORDIC_K_INV", self.constants["CORDIC_K_INV"]))
        
        # Math constants (allocate indices)
        math_consts = [
            "PI", "PI_2", "PI_4", "PI_INV", "TWO_PI",
            "E", "LN2", "LN10", "LN2_INV", "LN10_INV",
            "LOG2_E", "LOG10_E", "LOG2_10", "LOG10_2",
            "SQRT2", "SQRT2_INV",
            "ZERO", "ONE", "TWO", "HALF"
        ]
        
        idx = 69
        for name in math_consts:
            rom_data.append((idx, name, self.constants[name]))
            idx += 1
        
        # POW2_NEG_* constants (indices 89-155) for indexed CORDIC access
        # These are at index 89+i so CONST_IDX R3, R7, 89 gives 2^(-R7)
        for i in range(67):
            name = f"POW2_NEG_{i}"
            rom_data.append((89 + i, name, self.constants[name]))
        
        # NEG_INF at index 156 for FXTRACT zero case
        rom_data.append((156, "NEG_INF", self.constants["NEG_INF"]))
        
        return rom_data
    
    def print_summary(self):
        """Print summary of generated constants"""
        print("=== FPU Microcode Constants ===")
        print(f"\nCORDIC angles: {len(self.cordic_angles)} entries")
        print(f"CORDIC K factor: {self.cordic_k}")
        if self.cordic_k is not None:
            print(f"CORDIC 1/K: {Decimal(1) / self.cordic_k}")
        
        print("\n=== Sample Constants (decimal) ===")
        for name in ["PI", "E", "LN2", "SQRT2"]:
            if name in self.constants:
                print(f"{name:12} = {self.constants[name]}")
        
        print("\n=== ROM Layout ===")
        rom_data = self.get_constant_rom_data()
        print(f"Total ROM entries: {len(rom_data)}")
        print(f"ROM size required: {len(rom_data)} × 80 bits = {len(rom_data) * 10} bytes")

def main():
    """Test constant generation"""
    gen = ConstantGenerator()
    gen.generate_all()
    gen.print_summary()
    
    # Show a few VHDL format examples
    print("\n=== VHDL Format Examples ===")
    for name in ["PI", "E", "LN2"]:
        if name in gen.constants:
            print(gen.format_vhdl_constant(f"CONST_{name}", gen.constants[name]))

if __name__ == "__main__":
    main()
