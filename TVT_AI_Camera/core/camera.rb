# TVT_AI_Camera/core/camera.rb
#
# CameraManager provides read/write operations for the SketchUp camera and
# utilities to save/load camera presets. Designed to be used by the HtmlDialog
# callbacks in dialog.rb.

require 'sketchup.rb'
require 'json'

module TVT_AI_Camera
  module Core
    module CameraManager
      extend self

      PRESET_DICT = 'TVT_AI_Camera_Presets'

      # Read current active camera and return a Hash suitable for JSON serialization.
      def read_camera
        model = Sketchup.active_model
        view = model.active_view
        cam = view.camera

        # Collect camera vectors and parameters
        cam_hash = {}
        begin
          cam_hash['eye'] = [cam.eye.x.to_f, cam.eye.y.to_f, cam.eye.z.to_f]
          cam_hash['target'] = [cam.target.x.to_f, cam.target.y.to_f, cam.target.z.to_f]
          cam_hash['up'] = [cam.up.x.to_f, cam.up.y.to_f, cam.up.z.to_f]
        rescue => e
          UI.messagebox("TVT AI Camera: Failed to read camera vectors: #{e}")
        end

        # Field of view and focal length (if available)
        begin
          cam_hash['fov'] = (cam.fov.to_f rescue nil)
        rescue
          cam_hash['fov'] = nil
        end

        if cam.respond_to?(:focal_length)
          begin
            cam_hash['focal_length'] = (cam.focal_length.to_f rescue nil)
          rescue
            cam_hash['focal_length'] = nil
          end
        end

        # Perspective: try several ways to detect (camera may expose perspective or view may)
        perspective = nil
        begin
          perspective = cam.perspective if cam.respond_to?(:perspective)
        rescue
          perspective = nil
        end
        begin
          perspective = view.perspective if perspective.nil? && view.respond_to?(:perspective)
        rescue
        end
        # Normalize boolean or nil
        cam_hash['perspective'] = (perspective == true)

        cam_hash
      end

      # Write camera from a Hash payload. Accepts keys: eye, target, up, fov, focal_length, perspective
      # eye/target/up are arrays [x,y,z]. fov in degrees. focal_length in mm.
      def write_camera(payload)
        model = Sketchup.active_model
        view = model.active_view

        # Ensure payload is a Hash (if JSON string passed, parse it)
        if payload.is_a?(String)
          begin
            payload = JSON.parse(payload)
          rescue => e
            UI.messagebox("TVT AI Camera: Invalid JSON passed to write_camera: #{e}")
            return false
          end
        end

        begin
          eye = payload['eye']
          target = payload['target']
          up = payload['up']

          # Build Geom points/vectors when provided
          eye_pt = (eye && eye.size == 3) ? Geom::Point3d.new(eye[0].to_f, eye[1].to_f, eye[2].to_f) : nil
          tgt_pt = (target && target.size == 3) ? Geom::Point3d.new(target[0].to_f, target[1].to_f, target[2].to_f) : nil
          up_vec = if up && up.size == 3
                     Geom::Vector3d.new(up[0].to_f, up[1].to_f, up[2].to_f)
                   else
                     nil
                   end

          # Determine fov: prefer focal_length if provided and camera supports setting it
          fov_val = nil
          if payload.key?('focal_length') && payload['focal_length'] && view.camera.respond_to?(:focal_length=)
            # Try to set focal length on the existing camera if possible
            begin
              view.camera.focal_length = payload['focal_length'].to_f
            rescue
              # fallback to computing fov from focal length (assume 36mm sensor)
              fov_val = focal_length_to_fov(payload['focal_length'].to_f)
            end
          elsif payload.key?('fov') && payload['fov']
            fov_val = payload['fov'].to_f
          end

          # If no eye/target/up provided but fov/perspective provided, modify current camera
          if eye_pt.nil? || tgt_pt.nil? || up_vec.nil?
            cam = view.camera
            eye_pt ||= cam.eye.clone
            tgt_pt ||= cam.target.clone
            up_vec ||= cam.up.clone
          end

          # Create a new camera object and assign it
          new_cam = if fov_val
                      Sketchup::Camera.new(eye_pt, tgt_pt, up_vec, fov_val)
                    else
                      # preserve existing fov if not provided
                      Sketchup::Camera.new(eye_pt, tgt_pt, up_vec, view.camera.fov)
                    end

          # If focal_length provided and new_cam supports it, set it
          if payload.key?('focal_length') && payload['focal_length'] && new_cam.respond_to?(:focal_length=)
            begin
              new_cam.focal_length = payload['focal_length'].to_f
            rescue
            end
          end

          # Assign camera to view
          view.camera = new_cam

          # Perspective: attempt to set via view or camera
          if payload.key?('perspective')
            wanted = !!payload['perspective']
            begin
              if view.respond_to?(:perspective=)
                view.perspective = wanted
              elsif new_cam.respond_to?(:perspective=)
                new_cam.perspective = wanted
                view.camera = new_cam
              end
            rescue
              # ignore if API doesn't support explicit perspective toggling
            end
          end

          view.refresh
          true
        rescue => e
          UI.messagebox("TVT AI Camera: Failed to write camera: #{e}")
          false
        end
      end

      # Convert focal length (mm) to approximate FOV (degrees) using a 36mm full-frame sensor
      def focal_length_to_fov(focal_length_mm)
        return nil if focal_length_mm.nil? || focal_length_mm <= 0
        sensor = 36.0
        (2.0 * Math.atan(sensor / (2.0 * focal_length_mm))) * 180.0 / Math::PI
      end

      # Save a camera preset (store JSON under the model's attribute dictionary). If `create_scene` is true
      # also create a SketchUp Page (scene) capturing this camera.
      # payload: name (string), note (string optional), camera (hash) optional, create_scene (bool optional)
      def save_preset(payload)
        model = Sketchup.active_model
        pages = model.pages

        # Normalize payload
        if payload.is_a?(String)
          begin
            payload = JSON.parse(payload)
          rescue => e
            UI.messagebox("TVT AI Camera: Invalid JSON for save_preset: #{e}")
            return false
          end
        end

        name = (payload['name'] || "Camera #{Time.now.strftime('%Y-%m-%d %H:%M:%S')}").to_s
        note = payload['note'] || ''
        cam_hash = payload['camera'] || read_camera
        create_scene = payload['create_scene'] == true

        begin
          # store as JSON string under the preset dictionary
          model.set_attribute(PRESET_DICT, name, cam_hash.to_json)

          if create_scene
            # Apply camera then create a page to capture it
            write_camera(cam_hash)
            pages.add(name)
          end

          true
        rescue => e
          UI.messagebox("TVT AI Camera: Failed to save preset: #{e}")
          false
        end
      end

      # List saved presets (return Hash name => camera_hash)
      def list_presets
        model = Sketchup.active_model
        dict = model.attribute_dictionary(PRESET_DICT) || {}
        result = {}
        if dict.is_a?(Hash)
          dict.each do |k, v|
            begin
              result[k] = JSON.parse(v)
            rescue
              result[k] = nil
            end
          end
        else
          # attribute_dictionary returns nil if missing; use model.attribute_dictionaries?
          # Try to enumerate via model.attribute_dictionary(PRESET_DICT) when available
        end
        result
      end

      # Load a named preset and apply it
      def load_preset(name)
        model = Sketchup.active_model
        dict = model.attribute_dictionary(PRESET_DICT)
        return false unless dict && dict[name]
        begin
          cam_hash = JSON.parse(dict[name])
          write_camera(cam_hash)
          true
        rescue => e
          UI.messagebox("TVT AI Camera: Failed to load preset '#{name}': #{e}")
          false
        end
      end

    end # module CameraManager
  end # module Core
end # module TVT_AI_Camera
