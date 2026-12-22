# Loaded after Fluxpinel's Makefile. Use the same embedded program mode
# as xpin compile, preserving Ruby's runtime load for the external Unfile.
CFLAGS += -DFX_PROGRAM='"/@fluxpinel/app/main.rb"' -DFX_PROGRAM_NAME='"unspin"'
