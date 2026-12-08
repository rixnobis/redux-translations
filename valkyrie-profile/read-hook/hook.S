# Valkyrie Profile (USA disc 1) read hook: cdSeekFile and cdReadFile serve
# their loads from a host file through PCDRV instead of the drive. The code
# is linked at 0x801fe000 (cave.ld); install.lua puts it there and points
# the two functions at it.
    .set noreorder

# cdSeekFile($a0 = ctx, $a1 = idx): $v0 = 1 on success, 0 when busy.
    .globl seek
seek:
    lui   $t2, 0x8003
    lbu   $v0, -18964($t2)        # busy 0x8002b5ec
    nop
    bnez  $v0, seek_ret
    move  $v0, $zero
    sll   $t0, $a1, 2
    addu  $t0, $t0, $a0
    lwl   $t1, 7($t0)
    lwr   $t1, 4($t0)             # locs[idx]: BCD mm ss ff, size high byte
    addu  $t3, $a0, $a1
    lbu   $t3, 20484($t3)         # sizes[idx]
    sw    $t1, -18932($t2)        # 0x8002b60c position bytes
    srl   $t4, $t1, 16
    andi  $t4, $t4, 0xff00
    or    $t4, $t4, $t3
    sll   $t4, $t4, 11
    sw    $t4, -18984($t2)        # 0x8002b5d8 byte count
    sb    $zero, -18929($t2)      # 0x8002b60f
    sb    $zero, -18944($t2)      # 0x8002b600
    sw    $zero, -18968($t2)      # 0x8002b5e8
    li    $t3, 1
    sh    $t3, -18904($t2)        # 0x8002b628
    sb    $t3, -18902($t2)        # 0x8002b62a
    li    $v0, 1
seek_ret:
    jr    $ra
    nop

# bcd($a0) -> $v0, clobbers $t7
bcd:
    srl   $t7, $a0, 4
    sll   $v0, $t7, 1
    sll   $t7, $t7, 2
    addu  $t7, $t7, $v0
    jr    $ra
    subu  $v0, $a0, $t7

# cdReadFile($a0, $a1 = dest, $a2 = byte count or <= 0 for the one cdSeekFile set)
    .globl read
read:
    addiu $sp, $sp, -8
    sw    $ra, 4($sp)
    lui   $t2, 0x8003
    lbu   $v0, -18964($t2)
    nop
    bnez  $v0, read_ret
    move  $v0, $zero
    blez  $a2, 1f
    move  $t0, $a1               # dest
    sw    $a2, -18984($t2)
1:  lw    $t3, -18984($t2)       # byte count
    lbu   $a0, -18932($t2)
    jal   bcd
    nop
    li    $t5, 60
    mult  $v0, $t5
    mflo  $t4
    lbu   $a0, -18931($t2)
    jal   bcd
    nop
    addu  $t4, $t4, $v0
    li    $t5, 75
    mult  $t4, $t5
    mflo  $t4
    lbu   $a0, -18930($t2)
    jal   bcd
    nop
    addu  $t4, $t4, $v0
    addiu $t4, $t4, -150
    sll   $t4, $t4, 11           # byte offset in the host image
    lw    $t9, fdp1
    nop
    bnez  $t9, open_done
    nop
    break 0, 0x101             # PCinit
    la    $a0, name
    move  $a1, $a0
    move  $a2, $zero
    break 0, 0x103             # PCopen
    bnez  $v0, read_ret
    move  $v0, $zero
    addiu $t9, $v1, 1
    sw    $t9, fdp1
open_done:
    addiu $t9, $t9, -1
    move  $a0, $t9
    move  $a1, $t9
    move  $a2, $t4
    move  $a3, $zero
    break 0, 0x107             # PClseek
    bnez  $v0, read_ret
    move  $v0, $zero
    move  $a0, $zero
    move  $a1, $t9
    move  $a2, $t3
    move  $a3, $t0
    break 0, 0x105             # PCread
    bnez  $v0, read_ret
    move  $v0, $zero
    lui   $t2, 0x8003
    sw    $t0, -18968($t2)       # 0x8002b5e8 dest
    addu  $t1, $t0, $t3
    sw    $t1, -18980($t2)       # 0x8002b5dc end
    # What the drive's done interrupt does once the read has finished: drop
    # the state and busy flags, tell the library, call the registered object.
    sh    $zero, -18904($t2)     # 0x8002b628
    sb    $zero, -18964($t2)     # 0x8002b5ec busy
    lw    $a0, -18996($t2)       # 0x8002b5cc
    lw    $a1, -18912($t2)       # 0x8002b620
    jal   0x80014348
    nop
    lui   $t2, 0x8003
    lw    $a2, -18988($t2)       # 0x8002b5d4 callback object
    nop
    beqz  $a2, read_ok
    nop
    lw    $a1, -18936($t2)       # 0x8002b608
    lw    $v1, 4($a2)
    li    $v0, 1
    sb    $v0, -19000($t2)       # 0x8002b5c8
    lh    $a0, 24($v1)
    lw    $v0, 28($v1)
    nop
    jalr  $v0
    addu  $a0, $a2, $a0
    lui   $t2, 0x8003
    sb    $zero, -19000($t2)
read_ok:
    li    $v0, 1
read_ret:
    lw    $ra, 4($sp)
    addiu $sp, $sp, 8
    jr    $ra
    nop
fdp1:  .word 0
name:  .asciz "VALKYRIE.IMG"

