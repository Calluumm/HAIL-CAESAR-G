module HailKernels

using KernelAbstractions

if get(ENV, "HAIL_JULIA_DEVICE", "cpu") == "amdgpu"
    import AMDGPU
end

struct Fields
    rows::Cint
    columns::Cint
    spatial::Cint
    suspended::Cint
    spacing::Cdouble
    timestep::Cdouble
    gravity::Cdouble
    roughness::Cdouble
    threshold::Cdouble
    edgeslope::Cdouble
    froude::Cdouble
    elevation::Ptr{Cdouble}
    water::Ptr{Cdouble}
    qx::Ptr{Cdouble}
    qy::Ptr{Cdouble}
    qxs::Ptr{Cdouble}
    qys::Ptr{Cdouble}
    sediment::Ptr{Cdouble}
    velocity::Ptr{Cdouble}
    manning::Ptr{Cdouble}
    scan::Ptr{Cint}
end

function selectBackend()
    device = get(ENV, "HAIL_JULIA_DEVICE", "cpu")
    if device == "cpu"
        return CPU()
    elseif device == "amdgpu"
        AMDGPU.functional() || error("AMDGPU is not functional; check the GPU and ROCm installation")
        return AMDGPU.ROCBackend()
    end
    error("HAIL_JULIA_DEVICE must be cpu or amdgpu")
end

function selectMath()
    mode = get(ENV, "HAIL_JULIA_FASTMATH", "0")
    mode in ("0", "1") || error("HAIL_JULIA_FASTMATH must be 0 or 1")
    return Val(mode == "1")
end

const backend = selectBackend()
const fastmath = selectMath()
const workspace = Ref{Any}(nothing)

@inline function fluxValue(q, h, slope, roughness, timestep, gravity, ::Val{false})
    # Preserve the native model's integer exponent (10 / 3 == 3 in C++).
    return (q - gravity * h * timestep * slope) /
           (1 + gravity * h * timestep * roughness^2 * abs(q) / h^3)
end

@inline function fluxValue(q, h, slope, roughness, timestep, gravity, ::Val{true})
    @fastmath return (q - gravity * h * timestep * slope) /
                    (1 + gravity * h * timestep * roughness^2 * abs(q) / h^3)
end

@inline depthValue(water, a, b, c, d, timestep, spacing, ::Val{false}) =
    water + timestep * (a - b + c - d) / spacing

@inline function depthValue(water, a, b, c, d, timestep, spacing, ::Val{true})
    @fastmath return water + timestep * (a - b + c - d) / spacing
end

@inline function routeFace!(q, qs, velocity, elevation, water, sediment,
                           x, y, nx, ny, positive, negative, edge,
                           roughness, parameters, suspended, math)
    spacing, timestep, gravity, threshold, edgeslope, froude = parameters
    @inbounds if (water[y, x] > 0 || water[ny, nx] > 0) && elevation[ny, nx] > -9999
        h = max(elevation[y, x] + water[y, x], elevation[ny, nx] + water[ny, nx]) -
            max(elevation[ny, nx], elevation[y, x])
        if h > threshold
            slope = (elevation[ny, nx] + water[ny, nx] -
                     (elevation[y, x] + water[y, x])) / spacing
            slope = edge < 0 ? -edgeslope : edge > 0 ? edgeslope : slope
            discharge = fluxValue(q[y, x], h, slope, roughness, timestep, gravity, math)
            speed = sqrt(gravity * h)
            if discharge > 0 && (discharge / h) / speed > froude
                discharge = h * (speed * froude)
            end
            if discharge < 0 && abs(discharge / h) / speed > froude
                discharge = -(h * (speed * froude))
            end
            if discharge > 0 && discharge * timestep / spacing > water[y, x] / 4
                discharge = ((water[y, x] * spacing) / 5) / timestep
            end
            if discharge < 0 && abs(discharge * timestep / spacing) > water[ny, nx] / 4
                discharge = -((water[ny, nx] * spacing) / 5) / timestep
            end
            q[y, x] = discharge
            if suspended
                concentration = qs[y, x]
                if discharge > 0
                    concentration = discharge * (sediment[y, x] / water[y, x])
                elseif discharge < 0
                    concentration = discharge * (sediment[ny, nx] / water[ny, nx])
                end
                if concentration > 0 && concentration * timestep > sediment[y, x] * spacing / 4
                    concentration = ((sediment[y, x] * spacing) / 5) / timestep
                end
                if concentration < 0 && abs(concentration * timestep) > sediment[ny, nx] * spacing / 4
                    concentration = -((sediment[ny, nx] * spacing) / 5) / timestep
                end
                qs[y, x] = concentration
            end
            if discharge > 0
                velocity[positive, y, x] = discharge / h
            elseif discharge < 0
                velocity[negative, ny, nx] = -discharge / h
            end
        else
            q[y, x] = 0
            qs[y, x] = 0
        end
    end
end

@inline function routeCell!(elevation, water, qx, qy, qxs, qys, sediment,
                           velocity, manning, row, column, roughness, parameters,
                           spatial, suspended, math)
    @inbounds begin
        x, y = row + 1, column + 1
        if elevation[y, x] > -9999
            localroughness = spatial ? manning[y, x] : roughness
            xedge = row <= 2 ? -1 : row == size(water, 2) - 2 ? 1 : 0
            yedge = column <= 2 ? -1 : column == size(water, 1) - 2 ? 1 : 0
            routeFace!(qx, qxs, velocity, elevation, water, sediment,
                       x, y, x - 1, y, 8, 4, xedge,
                       localroughness, parameters, suspended, math)
            routeFace!(qy, qys, velocity, elevation, water, sediment,
                       x, y, x, y - 1, 2, 6, yedge,
                       localroughness, parameters, suspended, math)
        end
    end
end

@inline function depthCell!(elevation, water, qx, qy, qxs, qys, sediment,
                           row, column, timestep, spacing, suspended, math)
    depth = 0.0
    @inbounds begin
        x, y = row + 1, column + 1
        water[y, x] = depthValue(water[y, x], qx[y, x + 1], qx[y, x],
                                qy[y + 1, x], qy[y, x], timestep, spacing, math)
        if suspended
            sediment[y, x] = depthValue(sediment[y, x], qxs[y, x + 1], qxs[y, x],
                                        qys[y + 1, x], qys[y, x], timestep, spacing, math)
        end
        if water[y, x] > 0
            if elevation[y, x] == -9999
                water[y, x] = 0
            end
            depth = water[y, x]
        end
    end
    return depth
end

@kernel function routeKernel!(elevation, water, qx, qy, qxs, qys, sediment,
                             velocity, manning, scan, roughness, parameters,
                             spatial, suspended, math)
    slot, column = @index(Global, NTuple)
    @inbounds row = Int(scan[slot + 1, column + 1])
    if row > 0
        routeCell!(elevation, water, qx, qy, qxs, qys, sediment,
                   velocity, manning, row, column, roughness, parameters,
                   spatial, suspended, math)
    end
end

@kernel function depthKernel!(elevation, water, qx, qy, qxs, qys, sediment,
                             scan, depths, timestep, spacing, suspended, math)
    slot, column = @index(Global, NTuple)
    @inbounds begin
        row = Int(scan[slot + 1, column + 1])
        depths[slot, column] = row > 0 ?
            depthCell!(elevation, water, qx, qy, qxs, qys, sediment,
                       row, column, timestep, spacing, suspended, math) : 0.0
    end
end

function routeCpu!(arrays, fields, parameters, math)
    Threads.@threads :static for column in 1:Int(fields.columns)
        slot = 1
        @inbounds while arrays.scan[slot + 1, column + 1] > 0
            row = Int(arrays.scan[slot + 1, column + 1])
            routeCell!(arrays.elevation, arrays.water, arrays.qx, arrays.qy,
                       arrays.qxs, arrays.qys, arrays.sediment, arrays.velocity,
                       arrays.manning, row, column, fields.roughness, parameters,
                       fields.spatial != 0, fields.suspended != 0, math)
            slot += 1
        end
    end
end

function depthCpu!(arrays, fields, math)
    Threads.@threads :static for column in 1:Int(fields.columns)
        slot = 1
        deepest = 0.0
        @inbounds while arrays.scan[slot + 1, column + 1] > 0
            row = Int(arrays.scan[slot + 1, column + 1])
            depth = depthCell!(arrays.elevation, arrays.water, arrays.qx, arrays.qy,
                               arrays.qxs, arrays.qys, arrays.sediment, row, column,
                               fields.timestep, fields.spacing, fields.suspended != 0, math)
            deepest = max(deepest, depth)
            slot += 1
        end
        @inbounds arrays.depths[column] = deepest
    end
end

function wrapFields(fields)
    # TNT is row-major with halo cells; reverse dimensions, without transposing.
    shape = (Int(fields.columns) + 2, Int(fields.rows) + 2)
    wrap(pointer) = unsafe_wrap(Array, pointer, shape; own=false)
    return (; elevation=wrap(fields.elevation), water=wrap(fields.water),
            qx=wrap(fields.qx), qy=wrap(fields.qy),
            qxs=wrap(fields.qxs), qys=wrap(fields.qys),
            sediment=wrap(fields.sediment),
            velocity=unsafe_wrap(Array, fields.velocity, (9, shape...); own=false),
            manning=wrap(fields.manning),
            scan=unsafe_wrap(Array, fields.scan, reverse(shape); own=false))
end

function getWorkspace(host)
    previous = workspace[]
    if previous === nothing || size(previous.water) != size(host.water)
        allocate(array) = KernelAbstractions.allocate(backend, eltype(array), size(array))
        arrays = backend isa CPU ? host : map(allocate, host)
        shape = backend isa CPU ? (size(host.scan, 2) - 2,) :
                (size(host.scan, 1) - 2, size(host.scan, 2) - 2)
        depths = KernelAbstractions.allocate(backend, Float64, shape)
        workspace[] = (; arrays..., depths)
    end
    return workspace[]
end

function prepareFields(host, names)
    device = getWorkspace(host)
    if !(backend isa CPU)
        for name in names
            copyto!(getproperty(device, name), getproperty(host, name))
        end
        KernelAbstractions.synchronize(backend)
        return device
    end
    return (; host..., depths=device.depths)
end

function finishFields(host, device, names)
    KernelAbstractions.synchronize(backend)
    if !(backend isa CPU)
        for name in names
            copyto!(getproperty(host, name), getproperty(device, name))
        end
        KernelAbstractions.synchronize(backend)
    end
end

function routeFromC(pointer::Ptr{Cvoid})
    fields = unsafe_load(Ptr{Fields}(pointer))
    host = wrapFields(fields)
    names = (:elevation, :water, :qx, :qy, :qxs, :qys, :sediment, :velocity, :manning, :scan)
    device = prepareFields(host, names)
    parameters = (fields.spacing, fields.timestep, fields.gravity,
                  fields.threshold, fields.edgeslope, fields.froude)
    if backend isa CPU
        routeCpu!(device, fields, parameters, fastmath)
    else
        routeKernel!(backend)(device.elevation, device.water, device.qx, device.qy,
                              device.qxs, device.qys, device.sediment, device.velocity,
                              device.manning, device.scan, fields.roughness, parameters,
                              fields.spatial != 0, fields.suspended != 0, fastmath;
                              ndrange=(Int(fields.rows), Int(fields.columns)))
    end
    finishFields(host, device, (:qx, :qy, :qxs, :qys, :velocity))
    return 0.0
end

function depthFromC(pointer::Ptr{Cvoid})
    fields = unsafe_load(Ptr{Fields}(pointer))
    host = wrapFields(fields)
    device = prepareFields(host, (:elevation, :water, :qx, :qy, :qxs, :qys, :sediment, :scan))
    if backend isa CPU
        depthCpu!(device, fields, fastmath)
    else
        depthKernel!(backend)(device.elevation, device.water, device.qx, device.qy,
                              device.qxs, device.qys, device.sediment, device.scan,
                              device.depths, fields.timestep, fields.spacing,
                              fields.suspended != 0, fastmath;
                              ndrange=(Int(fields.rows), Int(fields.columns)))
    end
    finishFields(host, device, (:water, :sediment))
    return Float64(maximum(device.depths))
end

end
