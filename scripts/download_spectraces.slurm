#!/bin/bash
#----------------------------------------------------
# Sample Slurm job script
#   for TACC Lonstar6 SKX nodes
#
#   *** Serial Job on SKX Normal Queue ***
#
# Notes:
#
#   -- Copy/edit this script as desired.  Launch by executing
#      "sbatch sample.slurm" on a Lonstar6 login node.
#
#   -- Serial codes run on a single node (upper case N = 1).
#        A serial code ignores the value of lower case n,
#        but slurm needs a plausible value to schedule the job.
#
#   -- For a good way to run multiple serial executables at the
#        same time, execute "module load launcher" followed
#        by "module help launcher".

#----------------------------------------------------

#SBATCH -J SPEC_DWNLD                   # Job name
#SBATCH -o job_files/SPEC_DWNLD.o               # Name of stdout output file (%j corresponds to the job id)
#SBATCH -e job_files/SPEC_DWNLD.e               # Name of stderr error file (%j corresponds to the job id)
#SBATCH -p normal                       # Queue (partition) name
#SBATCH -N 1                            # Total # of nodes (must be 1 for serial)
#SBATCH -n 1                            # Total # of mpi tasks (should be 1 for serial)
#SBATCH -t 0:59:59                     # Run time (hh:mm:ss)
#SBATCH --mail-type=all                 # Send email at begin and end of job (can assign begin or end as well)
#SBATCH -A CCR26004                     # Allocation name (req'd if you have more than 1)

# Other commands must follow all #SBATCH directives...

#module load intel # Comment out for now, you might check available modules using "module avail"

# Launch serial code...
cd /work/11289/cmr4983/ls6/ECE382N-FINAL-Project-SP26-cmr4983-gwl459
scripts/download_spectraces.sh traces

# ---------------------------------------------------
