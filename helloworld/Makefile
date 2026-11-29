# DERELICT for criscv_soc (RV32I)
#   make            -> derelict.bin (load at 0x10000) + .elf / .lst
#   make hex        -> derelict.hex for $$readmemh, if you ever want it
#   make host       -> ./derelict_host (play it on your PC)
#   make HEXWIDTH=16  UART_BASE=0x00020000

CROSS     ?= CC=  /opt/riscv/bin/riscv64-unknown-elf-
CC        := $(CROSS)gcc
OBJCOPY   := $(CROSS)objcopy
SIZE      := $(CROSS)size
HEXWIDTH  ?= 32
UART_BASE ?= 0x00020000

CFLAGS  := -march=rv32i -mabi=ilp32 -Os -ffreestanding -fno-builtin \
           -fno-pic -msave-restore -Wall -Wextra -DUART_BASE=$(UART_BASE)u
LDFLAGS := -nostdlib -nostartfiles -T link.ld -Wl,--gc-sections

SRCS := crt0.S adventure.c platform_uart.c

all: derelict.bin derelict.lst

hex: derelict.hex

derelict.elf: $(SRCS) platform.h link.ld
	$(CC) $(CFLAGS) -ffunction-sections -fdata-sections $(SRCS) $(LDFLAGS) -lgcc -o $@
	$(SIZE) $@

derelict.bin: derelict.elf
	$(OBJCOPY) -O binary $< $@

derelict.lst: derelict.elf
	$(CROSS)objdump -d $< > $@

derelict.hex: derelict.bin
	python3 bin2hex.py $< $@ --width $(HEXWIDTH)

host: adventure.c platform_host.c platform.h
	cc -O2 -Wall -Wextra -o derelict_host adventure.c platform_host.c

clean:
	rm -f derelict.elf derelict.bin derelict.hex derelict.lst derelict_host

.PHONY: all hex host clean
