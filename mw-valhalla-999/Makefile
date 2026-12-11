# Reproducers: make run CLASS=ParentInfoValue PREVIEW=true (sources in reproducers/)
# Snapshot JDK:  CONF=release make configure images
# Checks:        make check
CLASS ?= ParentInfoIdentity
REPRODUCERS := reproducers
# ID ?= ...
JDK_HOME ?= $(HOME)/src/jdk

NO_WARNINGS_ERRORS := true

default: run

TOPDIR = ..
include $(TOPDIR)/make/MakeBase.gmk
include $(TOPDIR)/make/OpenJDK.gmk

base_jvm_args += -Xbatch
base_jvm_args += -XX:-BackgroundCompilation
base_jvm_args += -XX:-UseOnStackReplacement
base_jvm_args += -XX:CompileCommand=compileonly,$(CLASS)::test*
base_jvm_args += -XX:CompileCommand=printcompilation,$(CLASS)::*
base_jvm_args += -XX:CompileCommand=dontinline,$(CLASS)::test*
base_jvm_args += -XX:-TieredCompilation

# Use these exact JVM arguments, examples:
#
# Inspect which methods are compiled:
# JVM_ARGS=-XX:CompileCommand=printcompilation,*::*
#
# Narrow down the methods
# JVM_ARGS=-XX:CompileCommand=printcompilation,First::*
#
# Force all executions to run on interpreter
# JVM_ARGS="-Xint -XX:CompileCommand=printcompilation,First::*"
#
# Disable background compilation
# JVM_ARGS="-Xbatch -XX:CompileCommand=printcompilation,First::*"
#
# Stop at C1 compilation:
# JVM_ARGS="-XX:TieredStopAtLevel=3 -Xbatch -XX:CompileCommand=compileonly,First::test -XX:CompileCommand=printcompilation,First::*"
#
# Only C2 compilation:
# JVM_ARGS="-XX:-TieredCompilation -Xbatch -XX:CompileCommand=compileonly,First::test -XX:CompileCommand=printcompilation,First::*"
JVM_ARGS ?=

# Append to default JVM arguments, examples:
#
# Display the C2 machine independent IR:
# JVM_ARGS_APPEND=-XX:+PrintIdeal
#
# Display assembly, OptoAssembly output and bytecode
# JVM_ARGS_APPEND=-XX:CompileCommand=print,First::test
#
# Display assembly and OptoAssembly output (without bytecode)
# JVM_ARGS_APPEND=-XX:CompileCommand=printassembly,First::test
#
# Display inlining decisions
# JVM_ARGS_APPEND=-XX:CompileCommand=printinlining,Inline::test
#
# Display CPU information
# JVM_ARGS_APPEND=-Xlog:os+cpu=info
#
# Display method data, e.g. branch taken/not-taken counters while on interpreter
# It also works with release builds, but it needs to be prepended with `-XX:+UnlockDiagnosticVMOptions`.
# JVM_ARGS_APPEND=-XX:+PrintMethodData
# JVM_ARGS_APPEND="-XX:+UnlockDiagnosticVMOptions -XX:+PrintMethodData"
#
# Collects timing information about a compilation,
# i.e. it measures how much time was spent in individual compilation phases and optimization passes.
# Also repeat compilation to get more stable measurement of compilation times.
# JVM_ARGS_APPEND="-XX:+CITime -XX:RepeatCompilation=1000"
JVM_ARGS_APPEND ?=

ifdef JVM_ARGS_APPEND
  jvm_args += $(base_jvm_args)
  jvm_args += $(JVM_ARGS_APPEND)
else ifdef JVM_ARGS
  jvm_args += $(JVM_ARGS)
else
  jvm_args += $(base_jvm_args)
endif

PREVIEW ?= false

ifeq ($(PREVIEW),true)
  jvm_args += --enable-preview
  javac_args += --enable-preview
  javac_args += --source
  javac_args += 28
else
  javac_args =
endif

ifdef RR
  call_java += rr
endif

call_java += $(java)

run: clear-logs $(java)
> $(call_java) \
>   $(jvm_args) \
>   $(shell pwd)/$(REPRODUCERS)/$(CLASS).java
.PHONY: run

compile-run: clear-logs $(java)
> $(javac) $(javac_args) -d target $(REPRODUCERS)/$(CLASS).java
> $(call_java) \
>   $(jvm_args) \
>   -cp target $(CLASS)
.PHONY: compile-run

# Conventions and tests of this folder (CONVENTIONS.md); also run by the pre-commit hook and CI
check:
> tools/check.sh
.PHONY: check
