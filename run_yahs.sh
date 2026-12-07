#!/usr/bin/env bash

#SBATCH --job-name=elgaria_yahs
#SBATCH --array=1-4
#SBATCH --cpus-per-task=4
#SBATCH --mem=64g
#SBATCH --time=24:00:00
#SBATCH --output=yahs_%A_%a.out
#SBATCH --error=yahs_%A_%a.err
#SBATCH --mail-type=FAIL,END

set -euo pipefail


# ============================================================
# 1. ACTIVATE YOUR MAMBA ENVIRONMENT
# ============================================================

#source myconda
#eval "$(mamba shell hook --shell bash)"
#mamba activate /vf/users/sifordrl/conda/envs/hifi_env

set -euo pipefail

# Activate hifi_env directly inside the batch job
source /vf/users/sifordrl/conda/bin/activate \
    /vf/users/sifordrl/conda/envs/hifi_env

echo "CONDA_PREFIX=$CONDA_PREFIX"

which yahs
yahs --version


# ============================================================
# 2. PROJECT PATHS
# ============================================================

PROJDIR="/data/Wilson_Lab/projects/Group_Genome_Assembly/Elgaria_multicarinata"

ASSEMBLY_DIR="${PROJDIR}/assembly"
HICMAP_DIR="${PROJDIR}/scaffolding/hic_mapping"
OUTBASE="${PROJDIR}/scaffolding/yahs"

mkdir -p "$OUTBASE"


# ============================================================
# 3. DEFINE THE FOUR RUNS
#
# 1 = hap1, MAPQ 10
# 2 = hap1, MAPQ 0
# 3 = hap2, MAPQ 10
# 4 = hap2, MAPQ 0
# ============================================================

case "$SLURM_ARRAY_TASK_ID" in

    1)
        HAP="hap1"
        MAPQ=10
        FASTA="${ASSEMBLY_DIR}/Elgaria_11-03-26.asm.hic.hap1.p_ctg.fa"
        BAM="${HICMAP_DIR}/hap1/hap1.bwa-mem3.hic.bam"
        ;;

    2)
        HAP="hap1"
        MAPQ=0
        FASTA="${ASSEMBLY_DIR}/Elgaria_11-03-26.asm.hic.hap1.p_ctg.fa"
        BAM="${HICMAP_DIR}/hap1/hap1.bwa-mem3.hic.bam"
        ;;

    3)
        HAP="hap2"
        MAPQ=10
        FASTA="${ASSEMBLY_DIR}/Elgaria_11-03-26.asm.hic.hap2.p_ctg.fa"
        BAM="${HICMAP_DIR}/hap2/hap2.bwa-mem3.hic.bam"
        ;;

    4)
        HAP="hap2"
        MAPQ=0
        FASTA="${ASSEMBLY_DIR}/Elgaria_11-03-26.asm.hic.hap2.p_ctg.fa"
        BAM="${HICMAP_DIR}/hap2/hap2.bwa-mem3.hic.bam"
        ;;

    *)
        echo "Unexpected SLURM_ARRAY_TASK_ID: $SLURM_ARRAY_TASK_ID" >&2
        exit 1
        ;;

esac


# ============================================================
# 4. OUTPUT DIRECTORY
#
# Keep q0 and q10 completely separate.
# ============================================================

OUTDIR="${OUTBASE}/${HAP}/q${MAPQ}"

mkdir -p "$OUTDIR"
cd "$OUTDIR"

PREFIX="${HAP}_q${MAPQ}"


# ============================================================
# 5. CHECK INPUTS
# ============================================================

for FILE in "$FASTA" "$BAM"; do

    if [[ ! -s "$FILE" ]]; then
        echo "ERROR: missing or empty input:"
        echo "$FILE"
        exit 1
    fi

done


# YaHS expects the assembly FASTA to be indexed.
if [[ ! -s "${FASTA}.fai" ]]; then

    echo "FASTA index not found. Creating with samtools faidx..."

    samtools faidx "$FASTA"

fi


echo "============================================================"
echo "YaHS scaffolding"
echo
echo "Haplotype: $HAP"
echo "MAPQ:      $MAPQ"
echo "Assembly:  $FASTA"
echo "Hi-C BAM:  $BAM"
echo "Output:    $OUTDIR"
echo "Started:   $(date)"
echo "============================================================"


# ============================================================
# 6. RUN YaHS
#
# -q = minimum mapping quality
#
# q10:
#     only mappings with MAPQ >= 10 contribute
#
# q0:
#     all retained primary mappings contribute,
#     including low-MAPQ mappings
#
# ============================================================

yahs \
    -q "$MAPQ" \
    -o "$PREFIX" \
    "$FASTA" \
    "$BAM"


echo
echo "============================================================"
echo "YaHS finished"
echo
echo "Haplotype: $HAP"
echo "MAPQ:      $MAPQ"
echo "Finished:  $(date)"
echo
echo "Final FASTA:"
echo "${OUTDIR}/${PREFIX}_scaffolds_final.fa"
echo
echo "Final AGP:"
echo "${OUTDIR}/${PREFIX}_scaffolds_final.agp"
echo "============================================================"
