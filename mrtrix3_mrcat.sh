#!/bin/bash

#PBS -l nodes=1:ppn=1
#PBS -l walltime=00:20:00
#PBS -l vmem=30gb

# Load mrtrix3. Version 3 is currently the default for mrtrix.
#module load mrtrix

# Show commands running.
set -x 
set -e

# Validate that all inputs share the same critical acquisition metadata before merging.
python3 -c "
import json, sys

cfg = json.load(open('config.json'))
inputs = cfg.get('_inputs', [])

CHECK_FIELDS = ['PhaseEncodingDirection', 'TotalReadoutTime', 'EffectiveEchoSpacing']
warnings = []

for field in CHECK_FIELDS:
    values = [(i, inp.get('meta', {}).get(field)) for i, inp in enumerate(inputs)]
    present = [(i, v) for i, v in values if v is not None]

    if not present:
        warnings.append(f'WARNING: {field} is missing in all inputs -- output metadata will lack this field.')
        continue

    if len(present) < len(inputs):
        missing = [i for i, v in values if v is None]
        warnings.append(f'WARNING: {field} is missing in input(s) {missing} -- consistency cannot be fully verified.')

    unique_vals = list({v for _, v in present})
    if len(unique_vals) > 1:
        detail = ', '.join(f'input[{i}]={v}' for i, v in present)
        warnings.append(f'WARNING: {field} differs across inputs ({detail}) -- merging acquisitions with mismatched {field} may produce invalid data.')

if warnings:
    print('--- Metadata consistency check ---')
    for w in warnings:
        print(w)
    print('----------------------------------')
else:
    print('Metadata consistency check passed.')
"

# Parse input file names from config.json.
dwis=($(jq -r .dwis[] config.json))
bvals=($(jq -r .bvals[] config.json))
bvecs=($(jq -r .bvecs[] config.json))

# Inform user.
echo "Converting input files to mrtrix format..."

# Convert nifti to mif for use with mritrix3.
inputs=[];
for d in ${!dwis[@]}; do

	# Derive the JSON sidecar path from the DWI path and import it so that
	# BIDS metadata (e.g. PhaseEncodingDirection) is preserved through the merge.
	json="${dwis[$d]%.nii.gz}.json"
	json_opt=""
	[ -f "$json" ] && json_opt="-json_import $json"

	mrconvert -fslgrad ${bvecs[$d]} ${bvals[$d]} $json_opt ${dwis[$d]} raw${d}.mif --export_grad_mrtrix raw${d}.b -quiet -force

done

# Inform user.
echo "Merging dwi images..."

# Get the names of all available mif files.
inputs=$(ls raw*.mif)

# Concatenate all dwi inputs using mrcat.
mrcat $inputs dwi_out.mif

# Inform user.
echo "Converting output files to nifti format for storage..."

# Make an output directory.
mkdir -p output

# Convert mif back to nifti for storage.
mrconvert dwi_out.mif output/dwi.nii.gz -export_grad_fsl output/dwi.bvecs output/dwi.bvals -export_grad_mrtrix dwi_out.b -json_export output/dwi.json -quiet -force

# Remove temp files.
rm raw*.b raw*.mif dwi_out.b dwi_out.mif

# Write product.json so brainlife archives key metadata from the first input
# (e.g. PhaseEncodingDirection) onto the output dataset object.
python3 -c "
import json
cfg = json.load(open('config.json'))
meta = cfg['_inputs'][0].get('meta', {})
keep = ['PhaseEncodingDirection', 'TotalReadoutTime', 'EffectiveEchoSpacing',
        'subject', 'session', 'run', 'MagneticFieldStrength', 'Manufacturer',
        'ManufacturersModelName', 'EchoTime', 'RepetitionTime']
product = {'meta': {k: meta[k] for k in keep if k in meta}}
json.dump(product, open('product.json', 'w'), indent=2)
print('product.json written:', product)
"


