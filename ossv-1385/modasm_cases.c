/* OSSV-1385: module asm that Fil-C's compiler pass (FilPizlonator.cpp, compileModuleAsm) must accept or refuse with
   a compile error. ossv-1385/modasm_test.sh compiles this file with -DCASE=<n>:
     0          no module asm: the object the accepted cases must match (the same symbols and sections)
     1          Boost's gdb pretty-printer block (boost/json/detail/gdb_printers.hpp), as in Boost.JSON
     2          another .debug_gdb_scripts block: bare section name, no flags, .asciz, .string, strings and bytes lists
     3          the same with @progbits and the "S" flag only
     4          directives Fil-C knew before: .filc_weak of modasm_weak, .filc_rename of a missing symbol
     101-111    refused: the comment of each says what the error must name */
#ifndef CASE
#define CASE 0
#endif
#ifdef __cplusplus
#define EXTERN_C extern "C"
#else
#define EXTERN_C
#endif

#if CASE == 1
__asm__(".pushsection \".debug_gdb_scripts\", \"MS\",%progbits,1\n"
        ".ascii \"\\4gdb.inlined-script.BOOST_JSON_DETAIL_GDB_PRINTERS_HPP\\n\"\n"
        ".ascii \"import gdb\\n\"\n"
        ".ascii \"class printer:\\n  \\\"quoted\\\" pass\\n\"\n"
        ".byte 0\n"
        ".popsection\n");
#elif CASE == 2
__asm__(".pushsection .debug_gdb_scripts\n"
        ".byte 1\n"
        ".asciz \"/usr/share/gdb/printers.py\"\n"
        ".string \"a\", \"b\"\n"
        ".ascii \"x\", \"y\"\n"
        ".byte 4, 0, 255\n"
        ".popsection\n");
#elif CASE == 3
__asm__(".pushsection \".debug_gdb_scripts\", \"S\", @progbits, 1\n"
        ".asciz \"\\4gdb.inlined-script.x\\nimport gdb\\n\"\n"
        ".popsection\n");
#elif CASE == 4
__asm__(".filc_weak modasm_weak\n"
        ".filc_rename modasm_missing, modasm_renamed\n");
#elif CASE == 101 /* unknown directive .foo_directive */
__asm__(".foo_directive 1\n");
#elif CASE == 102 /* .pushsection of another section: .text */
__asm__(".pushsection .text\n"
        ".byte 0x13\n"
        ".popsection\n");
#elif CASE == 103 /* the allocated flag "a" */
__asm__(".pushsection \".debug_gdb_scripts\", \"aMS\",%progbits,1\n"
        ".byte 0\n"
        ".popsection\n");
#elif CASE == 104 /* a label in the block: x */
__asm__(".pushsection \".debug_gdb_scripts\", \"MS\",%progbits,1\n"
        "x:\n"
        ".byte 0\n"
        ".popsection\n");
#elif CASE == 105 /* an instruction in the block: addi */
__asm__(".pushsection \".debug_gdb_scripts\", \"MS\",%progbits,1\n"
        "addi a0, a0, 1\n"
        ".popsection\n");
#elif CASE == 106 /* no .popsection */
__asm__(".pushsection \".debug_gdb_scripts\", \"MS\",%progbits,1\n"
        ".byte 0\n");
#elif CASE == 107 /* another directive in the block: .incbin */
__asm__(".pushsection \".debug_gdb_scripts\", \"MS\",%progbits,1\n"
        ".incbin \"/etc/passwd\"\n"
        ".popsection\n");
#elif CASE == 108 /* another section type: @nobits */
__asm__(".pushsection \".debug_gdb_scripts\", \"MS\",@nobits,1\n"
        ".byte 0\n"
        ".popsection\n");
#elif CASE == 109 /* .section, not .pushsection: unknown directive .section */
__asm__(".section .debug_gdb_scripts\n"
        ".byte 0\n");
#elif CASE == 110 /* a string with no closing quote */
__asm__(".pushsection .debug_gdb_scripts\n"
        ".ascii \"abc\n"
        ".popsection\n");
#elif CASE == 111 /* a byte above 255: 256 */
__asm__(".pushsection .debug_gdb_scripts\n"
        ".byte 256\n"
        ".popsection\n");
#endif

#include <stdio.h>

EXTERN_C int modasm_weak(void) { return 4; }
int modasm_case(void) { return CASE; }

int main(void) {
  printf("case %d %d\n", modasm_case(), modasm_weak());
  return 0;
}
